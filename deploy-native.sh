#!/bin/bash
# ==============================================================================
# MikroBILL deploy-native для Debian 13 (без Docker, systemd).
# Идемпотентен: повторный запуск не задаёт вопросов и не трогает данные.
# Обновление обвязки = скачать ЭТОТ скрипт заново и запустить (модули re-fetch).
#
# Блоки:
# 01. Константы, проверки, взаимное исключение с Docker-таргетом.
# 02. Пакеты (PHP 8.4 штатный trixie, Sury не нужен).
# 03. .NET 6 ASP.NET Core runtime + WP-CLI (sha256-пин).
# 04. Локали ru_RU/en_US.
# 05. Тюнинг PHP/Apache drop-in файлами (системные конфиги не sed-им).
# 06. Каталоги /mikrobill-data, bind mounts + fstab.
# 07. MariaDB: drop-in, init datadir, старт через systemd.
# 08. Параметры: native.env / интерактив (только tty).
# 09. Модули с RAW main + оркестратор + паспорт.
# 10. systemd units, первый прогон setup.
# 11. nftables: точечная таблица policy accept (как в deploy.sh).
# 12. fail2ban: два автономных jail, без [DEFAULT].
# 13. Проверки, ИТОГО.
# ==============================================================================
set -u

# ------------------------------------------------------------------------------
# 01. Константы, проверки.
# ------------------------------------------------------------------------------
DATA="/mikrobill-data"
MARKER="$DATA/native.env"
MODULE_DIR="/opt/mikrobill-modules"
SETUP="/opt/mikrobill-native-setup.sh"
RAW="https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main"
NFT_FILE="/etc/nftables.d/mikrobill.nft"
JAIL_WEB="/etc/fail2ban/jail.d/mikrobill.local"
JAIL_MYSQL="/etc/fail2ban/jail.d/mikrobill-mysql.local"
FILTER_FILE="/etc/fail2ban/filter.d/mikrobill.conf"
NATIVE_VERSION="1.0.0"

die()  { echo "ОШИБКА: $*" >&2; exit 1; }
warn() { echo "ВНИМАНИЕ: $*" >&2; }

[ "$(id -u)" = "0" ] || die "запусти от root"

# os-release — только в подоболочке (NAME/VERSION не должны перетирать наши).
if [ -r /etc/os-release ]; then
    ( . /etc/os-release
      [ "${ID:-}" = "debian" ] && [ "${VERSION_ID:-}" = "13" ] ) \
      || warn "ожидался Debian 13, продолжаю на свой страх"
fi

# Взаимное исключение: живой Docker-контейнер占用 порты и те же данные.
if command -v docker >/dev/null 2>&1 && docker inspect mikrobill >/dev/null 2>&1; then
    die "обнаружен Docker-таргет (контейнер mikrobill): сначала bash undeploy.sh --keep-data"
fi

for p in 80 443 7402 3306; do
    if timeout 2 bash -c "</dev/tcp/127.0.0.1/$p" 2>/dev/null; then
        warn "порт $p уже кем-то занят — установка может не подняться"
    fi
done

# ------------------------------------------------------------------------------
# 02. Пакеты.
# ------------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
apt-get update || die "apt-get update не удался"
apt-get install -y \
    apache2 mariadb-server mariadb-client \
    php8.4 libapache2-mod-php8.4 php8.4-cli \
    php8.4-mysql php8.4-curl php8.4-mbstring php8.4-xml php8.4-gmp php8.4-common \
    php8.4-gd php8.4-zip php8.4-intl \
    cron nftables fail2ban ca-certificates curl wget unzip jq openssl locales \
    || die "установка пакетов не удалась"
php -m | grep -qi '^exif$' || warn "php exif не найден — биллинг может ругаться"

# ------------------------------------------------------------------------------
# 03. .NET 6 + WP-CLI (как в Dockerfile).
# ------------------------------------------------------------------------------
if [ ! -x /usr/share/dotnet/dotnet ]; then
    curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh || die "dotnet-install.sh не скачался"
    bash /tmp/dotnet-install.sh --channel 6.0 --runtime aspnetcore --install-dir /usr/share/dotnet \
        || die "установка .NET 6 не удалась"
    rm -f /tmp/dotnet-install.sh
fi
ln -sf /usr/share/dotnet/dotnet /usr/local/bin/dotnet

if [ ! -x /usr/local/bin/wp ]; then
    curl -fsSL -o /usr/local/bin/wp \
        https://github.com/wp-cli/wp-cli/releases/download/v2.12.0/wp-cli-2.12.0.phar || die "wp-cli не скачался"
    echo "ce34ddd838f7351d6759068d09793f26755463b4a4610a5a5c0a97b68220d85c  /usr/local/bin/wp" \
        | sha256sum -c - || die "wp-cli sha256 не совпал"
    chmod +x /usr/local/bin/wp
fi

# ------------------------------------------------------------------------------
# 04. Локали (данные генерируем, выбор — MB_LOCALE в 00-common).
# ------------------------------------------------------------------------------
for l in ru_RU.UTF-8 en_US.UTF-8; do
    grep -q "^$l UTF-8" /etc/locale.gen 2>/dev/null || echo "$l UTF-8" >> /etc/locale.gen
done
locale-gen || warn "locale-gen не удался — будет fallback C.UTF-8"

# ------------------------------------------------------------------------------
# 05. Тюнинг drop-in файлами: удаляется чисто, системные конфиги не трогаем.
# ------------------------------------------------------------------------------
for sapi in apache2 cli; do
    install -d "/etc/php/8.4/$sapi/conf.d"
    cat > "/etc/php/8.4/$sapi/conf.d/99-mikrobill.ini" <<'INI'
memory_limit = 256M
upload_max_filesize = 64M
post_max_size = 64M
max_execution_time = 300
max_input_vars = 3000
opcache.interned_strings_buffer = 16
opcache.max_accelerated_files = 20000
opcache.revalidate_freq = 60
INI
done

cat > /etc/apache2/conf-available/mikrobill.conf <<'CONF'
ServerName localhost
<Directory /var/www/html>
    AllowOverride All
</Directory>
CONF
cat > /etc/apache2/conf-available/mikrobill-mpm.conf <<'CONF'
<IfModule mpm_prefork_module>
    StartServers 2
    MinSpareServers 2
    MaxSpareServers 5
    MaxRequestWorkers 15
    MaxConnectionsPerChild 1000
</IfModule>
CONF
a2enmod php8.4 rewrite ssl headers >/dev/null 2>&1 || warn "a2enmod вернул ошибку"
a2enconf mikrobill mikrobill-mpm >/dev/null 2>&1 || warn "a2enconf вернул ошибку"

# ------------------------------------------------------------------------------
# 06. Каталоги данных, bind mounts + fstab (переживают reboot).
# mariadb останавливаем ДО bind: пакетный сервис уже мог стартовать на штатном datadir.
# ------------------------------------------------------------------------------
mkdir -p "$DATA"/mysql "$DATA"/web "$DATA"/data "$DATA"/acme "$DATA"/cert \
         "$DATA"/logs "$DATA"/secrets "$DATA"/apache
mkdir -p /var/lib/mysql /var/www/html /var/MikroBILL /root/.acme.sh /etc/apache2/cert
systemctl stop mariadb 2>/dev/null || true

grep -qF '# mikrobill-native binds' /etc/fstab || printf '\n# mikrobill-native binds\n' >> /etc/fstab
for pair in "mysql:/var/lib/mysql" "web:/var/www/html" "data:/var/MikroBILL" \
            "acme:/root/.acme.sh" "cert:/etc/apache2/cert"; do
    src="$DATA/${pair%%:*}"; dst="${pair#*:}"
    mountpoint -q "$dst" || mount --bind "$src" "$dst" || die "bind $src -> $dst не удался"
    line="$src $dst none bind 0 0"
    grep -qF "$line" /etc/fstab || printf '%s\n' "$line" >> /etc/fstab
done

install -d /etc/systemd/system/mariadb.service.d /etc/systemd/system/apache2.service.d
printf '[Unit]\nRequiresMountsFor=/var/lib/mysql\n' \
    > /etc/systemd/system/mariadb.service.d/10-mikrobill-mounts.conf
printf '[Unit]\nRequiresMountsFor=/var/www/html /etc/apache2/cert\n' \
    > /etc/systemd/system/apache2.service.d/10-mikrobill-mounts.conf
systemctl daemon-reload

HOST_TZ=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)

# ------------------------------------------------------------------------------
# 07. MariaDB: drop-in, init datadir (bind мог накрыть пустой каталог), старт.
# log_error в datadir -> /mikrobill-data/mysql/*.err: jail как в Docker-таргете.
# ------------------------------------------------------------------------------
cat > /etc/mysql/mariadb.conf.d/99-mikrobill.cnf <<'CNF'
[mysqld]
bind-address = 0.0.0.0
skip-name-resolve
skip-log-bin
max_allowed_packet = 64M
log_error = /var/lib/mysql/mikrobill.err
log_warnings = 2
CNF
if [ ! -d /var/lib/mysql/mysql ]; then
    mariadb-install-db --user=mysql --datadir=/var/lib/mysql >/dev/null || die "init datadir не удался"
fi
chown -R mysql:mysql /var/lib/mysql /var/run/mysqld 2>/dev/null || true
systemctl enable --now mariadb || die "mariadb не стартовал"
for i in $(seq 1 30); do
    mysqladmin ping --silent 2>/dev/null && break
    sleep 2
done

# ------------------------------------------------------------------------------
# 08. Параметры: native.env > интерактив (только tty). Вопросы как в deploy.sh.
# ------------------------------------------------------------------------------
write_marker() {
    ( umask 077
      {
        printf 'MB_NATIVE=1\n'
        printf 'MB_HOST_NETWORK=1\n'
        printf 'TZ=%q\n'              "$HOST_TZ"
        printf 'MB_VERSION=%q\n'      "${MB_VERSION:-stable}"
        printf 'ENABLE_WP=%q\n'       "${ENABLE_WP:-0}"
        printf 'MB_DOMAIN=%q\n'       "${MB_DOMAIN:-}"
        printf 'MB_LK_PREFIX=%q\n'    "${MB_LK_PREFIX:-lk}"
        printf 'MB_LOCALE=%q\n'       "${MB_LOCALE:-ru_RU.UTF-8}"
        printf 'WEB_URL=%q\n'         "${WEB_URL:-}"
        printf 'ADMIN_LOGIN=%q\n'     "$ADMIN_LOGIN"
        printf 'ADMIN_PASSWORD=%q\n'  "$ADMIN_PASSWORD"
        printf 'WP_ADMIN_NETWORKS=%q\n' "${WP_ADMIN_NETWORKS:-}"
      } > "$MARKER" )
}

if [ -s "$MARKER" ]; then
    # shellcheck disable=SC1090
    . "$MARKER"
else
    [ -t 0 ] || die "первый запуск требует терминал: скачай файл и запусти (curl -fsSL -o deploy-native.sh <URL> && bash deploy-native.sh), не через curl | bash"

    read -r -p "Канал биллинга stable/beta [stable]: " MB_VERSION < /dev/tty
    MB_VERSION=${MB_VERSION:-stable}
    case "$MB_VERSION" in stable|beta) ;; *) die "канал должен быть stable или beta";; esac

    read -r -p "Локаль ядра, форматы дат/чисел [ru_RU.UTF-8]: " MB_LOCALE < /dev/tty
    MB_LOCALE=${MB_LOCALE:-ru_RU.UTF-8}
    printf '%s' "$MB_LOCALE" | grep -Eq '^[A-Za-z0-9_.-]+$' || die "некорректное имя локали (пример: ru_RU.UTF-8)"

    read -r -p "Домен (пусто = работа по IP, HTTPS делает ядро в GUI): " MB_DOMAIN < /dev/tty
    MB_DOMAIN=$(printf '%s' "$MB_DOMAIN" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
    if [ -n "$MB_DOMAIN" ]; then
        printf '%s' "$MB_DOMAIN" | grep -Eq '^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,63}$' \
            || die "некорректный домен: $MB_DOMAIN"
        getent ahosts "$MB_DOMAIN" >/dev/null 2>&1 || warn "DNS: $MB_DOMAIN пока не резолвится — ACME повторится на следующем старте"
    fi

    read -r -p "Ставить WordPress-сайт? 0/1 [0]: " ENABLE_WP < /dev/tty
    ENABLE_WP=${ENABLE_WP:-0}
    case "$ENABLE_WP" in 0|1) ;; *) die "ENABLE_WP должен быть 0 или 1";; esac
    if [ "$ENABLE_WP" = "1" ] && [ -z "$MB_DOMAIN" ]; then
        die "WordPress требует домен (сертификат ACME). Перезапусти и укажи домен."
    fi

    MB_LK_PREFIX=lk; WEB_URL=""; WP_ADMIN_NETWORKS=""
    if [ "$ENABLE_WP" = "1" ]; then
        read -r -p "Префикс поддомена ЛК [lk]: " MB_LK_PREFIX < /dev/tty
        MB_LK_PREFIX=${MB_LK_PREFIX:-lk}
        printf '%s' "$MB_LK_PREFIX" | grep -Eq '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$' || die "некорректный префикс"
        [ "$MB_LK_PREFIX" != "www" ] || die "префикс www зарезервирован"
        WEB_URL="https://${MB_LK_PREFIX}.${MB_DOMAIN}"
        read -r -p "CIDR для доступа к wp-admin через запятую (пусто = не ограничивать, защитит fail2ban): " WP_ADMIN_NETWORKS < /dev/tty
    fi

    read -r -p "Логин админа биллинга [Admin]: " ADMIN_LOGIN < /dev/tty
    ADMIN_LOGIN=${ADMIN_LOGIN:-Admin}
    printf '%s' "$ADMIN_LOGIN" | grep -Eq '^[A-Za-z0-9_-]{3,32}$' || die "логин: 3-32 символа, A-Za-z0-9_-"
    [ "$(printf '%s' "$ADMIN_LOGIN" | tr 'A-Z' 'a-z')" != "root" ] || die "логин root запрещён"

    read -r -s -p "Пароль админа (пусто = сгенерировать, минимум 12, без ':'): " ADMIN_PASSWORD < /dev/tty; echo
    if [ -z "$ADMIN_PASSWORD" ]; then
        ADMIN_PASSWORD=$(openssl rand -hex 12)
        echo "Сгенерирован пароль админа: $ADMIN_PASSWORD"
    else
        [ "${#ADMIN_PASSWORD}" -ge 12 ] || die "пароль короче 12 символов"
        case "$ADMIN_PASSWORD" in *:*) die "символ ':' в пароле запрещён";; esac
        read -r -s -p "Повтори пароль: " P2 < /dev/tty; echo
        [ "$ADMIN_PASSWORD" = "$P2" ] || die "пароли не совпали"
    fi
    write_marker
fi

# ------------------------------------------------------------------------------
# 09. Модули с RAW main (на хосте, образа нет) + оркестратор + паспорт.
# ------------------------------------------------------------------------------
mkdir -p "$MODULE_DIR"
for m in 00-common 01-system-shims 02-bind-mounts 03-secrets 04-mariadb \
         05-web 06-mikrobill-install 07-mikrobill-supervisor; do
    curl -fsSL --retry 3 --retry-delay 5 -o "$MODULE_DIR/$m.sh" "$RAW/modules/$m.sh" \
        || die "не скачался модуль $m"
    bash -n "$MODULE_DIR/$m.sh" || die "bash -n не прошёл: $m"
done
curl -fsSL --retry 3 --retry-delay 5 -o "$SETUP" "$RAW/native-setup.sh" || die "не скачался native-setup.sh"
bash -n "$SETUP" || die "bash -n не прошёл: native-setup.sh"
chmod +x "$SETUP"

{
    echo "version=native-$NATIVE_VERSION"
    echo "mode=native"
    echo "build_date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    ( . /etc/os-release; echo "debian=$PRETTY_NAME" )
    echo "php=$(php -r 'echo PHP_VERSION;')"
    echo "dotnet=$(dotnet --list-runtimes 2>/dev/null | grep -m1 'Microsoft.AspNetCore.App 6' | awk '{print $2}')"
    echo "mariadb=$(dpkg-query -W -f='${Version}' mariadb-server 2>/dev/null)"
    echo "apache=$(dpkg-query -W -f='${Version}' apache2 2>/dev/null)"
    echo "wp_cli=$(wp --version --allow-root 2>/dev/null | awk '{print $2}')"
} > /opt/mikrobill-build-info

# ------------------------------------------------------------------------------
# 10. systemd units. Пишем ДО setup: установщик биллинга вызывает настоящий
# systemctl (start/restart mikrobill, apache2) — он должен попадать в наши юниты.
# ------------------------------------------------------------------------------
install -d /etc/mikrobill
printf 'LANG=%s\nTZ=%s\n' "${MB_LOCALE:-ru_RU.UTF-8}" "$HOST_TZ" > /etc/mikrobill/runtime.env
# Страховка ICU (trixie libicu76): раскомментировать, если ядро ругнётся на ICU.
# printf 'CLR_ICU_VERSION_OVERRIDE=76\n' >> /etc/mikrobill/runtime.env

cat > /etc/systemd/system/mikrobill.service <<'UNIT'
[Unit]
Description=MikroBILL billing core (native)
After=network-online.target mariadb.service apache2.service mikrobill-setup.service
Wants=network-online.target
RequiresMountsFor=/var/MikroBILL /root/.acme.sh
ConditionPathExists=/var/MikroBILL/bin/MikroBILL.dll

[Service]
Type=simple
WorkingDirectory=/var/MikroBILL
Environment=DOTNET_ROOT=/usr/share/dotnet
Environment=LC_NUMERIC=C.UTF-8
EnvironmentFile=-/etc/mikrobill/runtime.env
ExecStart=/usr/share/dotnet/dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER
Restart=always
RestartSec=5
KillSignal=SIGTERM
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
UNIT

cat > /etc/systemd/system/mikrobill-setup.service <<'UNIT'
[Unit]
Description=MikroBILL native setup (idempotent modules 00/03/04/06/05)
After=network-online.target mariadb.service apache2.service
Wants=network-online.target
RequiresMountsFor=/mikrobill-data /var/lib/mysql /var/www/html /var/MikroBILL

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/bash /opt/mikrobill-native-setup.sh
Restart=on-failure
RestartSec=30
TimeoutStartSec=1800

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable apache2 mariadb cron >/dev/null 2>&1 || warn "enable системных сервисов вернул ошибку"
systemctl restart apache2 || die "apache2 не стартовал"
# Первый прогон: скачивание MikroBILL (+ WP) может занять минуты.
systemctl enable --now mikrobill-setup.service \
    || die "setup не удался: journalctl -u mikrobill-setup -n 100; лог: $DATA/setup.log"
systemctl enable --now mikrobill.service || die "mikrobill не стартовал: journalctl -u mikrobill -n 100"

# ------------------------------------------------------------------------------
# 11. nftables: точечная таблица policy accept (идентично deploy.sh).
# ------------------------------------------------------------------------------
mkdir -p /etc/nftables.d
cat > "$NFT_FILE" <<'NFT'
# MikroBILL: rate-limit новых соединений. policy accept, чужие таблицы не трогаем.
destroy table inet mikrobill
table inet mikrobill {
    chain input {
        type filter hook input priority 0; policy accept;
        # over — обязательно; counter — для наблюдаемости; lo не лимитируем.
        iifname != "lo" tcp dport { 80, 443, 7402, 3306 } ct state new meter mb_rl4 { ip saddr limit rate over 60/minute burst 20 packets } counter drop
        iifname != "lo" tcp dport { 80, 443, 7402, 3306 } ct state new meter mb_rl6 { ip6 saddr limit rate over 60/minute burst 20 packets } counter drop
    }
}
NFT
nft -f "$NFT_FILE" || warn "nft правила не применились — разберись до боевого трафика"
if [ -f /etc/nftables.conf ]; then
    grep -qF "include \"$NFT_FILE\"" /etc/nftables.conf || \
        printf '\n# MikroBILL rate-limit\ninclude "%s"\n' "$NFT_FILE" >> /etc/nftables.conf
else
    warn "/etc/nftables.conf нет — правила живут до перезагрузки; при появлении файла добавь include \"$NFT_FILE\""
fi

# ------------------------------------------------------------------------------
# 12. fail2ban: два автономных jail, без [DEFAULT]. Логи нативные, проброс не нужен.
# ------------------------------------------------------------------------------
mkdir -p /etc/fail2ban/jail.d /etc/fail2ban/filter.d
cat > "$FILTER_FILE" <<'F2B'
[Definition]
# Apache combined. Неудачный вход WP = POST wp-login.php со статусом 200
# (успех = 302, в jail не попадает). xmlrpc.php закрыт в Apache (403).
# Админка биллинга неудачные входы НЕ логирует — её защита: пароль + rate-limit.
failregex = ^<HOST> \S+ \S+ \[[^\]]+\] "POST /(?:wp/)?wp-login\.php[^"]*" 200 \d+
ignoreregex =
datepattern = %%d/%%b/%%Y:%%H:%%M:%%S %%z
F2B

cat > "$JAIL_WEB" <<'JAIL'
[mikrobill]
enabled = true
port = 80,443
filter = mikrobill
backend = polling
logpath = /var/log/apache2/*access.log
maxretry = 5
findtime = 600
bantime = 3600
ignoreip = 127.0.0.1/8 ::1
banaction = nftables-multiport[blocktype=drop]
JAIL

cat > "$JAIL_MYSQL" <<'JAIL'
[mikrobill-mysql]
enabled = true
port = 3306
filter = mysqld-auth
backend = polling
logpath = /mikrobill-data/mysql/*.err
maxretry = 3
findtime = 600
bantime = 3600
ignoreip = 127.0.0.1/8 ::1
banaction = nftables-multiport[blocktype=drop]
JAIL

ERR_OK=0
for _ in $(seq 1 60); do
    if ls "$DATA"/mysql/*.err >/dev/null 2>&1; then ERR_OK=1; break; fi
    sleep 1
done
[ "$ERR_OK" = "1" ] || warn "mysql/*.err ещё нет — jail mikrobill-mysql может не стартовать; перезапусти deploy после подъёма БД"

systemctl enable --now fail2ban || warn "fail2ban не стартовал"
for _ in $(seq 1 10); do
    fail2ban-client ping >/dev/null 2>&1 && break
    sleep 1
done
fail2ban-client -t || die "fail2ban: невалидный конфиг (проверь filter.d/jail.d), баны НЕ работают"
fail2ban-client reload || true

# ------------------------------------------------------------------------------
# 13. Проверки (|| true) и ИТОГО.
# ------------------------------------------------------------------------------
echo "--- проверки ---"
for s in mariadb apache2 cron mikrobill-setup mikrobill fail2ban; do
    echo "$s: $(systemctl is-active "$s" 2>/dev/null || true)"
done
for p in 80 443 7402 3306; do
    if timeout 3 bash -c "</dev/tcp/127.0.0.1/$p" 2>/dev/null; then echo "порт $p: OPEN"; else echo "порт $p: CLOSED (443 появится после выпуска серта)"; fi
done
fail2ban-client status mikrobill || true
fail2ban-client status mikrobill-mysql || true

IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[ -s "$DATA/secrets/admin_password" ] && ADMIN_PASSWORD=$(cat "$DATA/secrets/admin_password")
DB_PASS=$(cat "$DATA/secrets/db_password" 2>/dev/null || echo '?')
echo
echo "========================= ИТОГО (native) ========================="
if [ -n "${MB_DOMAIN:-}" ] && [ "${ENABLE_WP:-0}" = "1" ]; then
    echo "Сайт:      https://${MB_DOMAIN}"
    echo "ЛК:        https://${MB_LK_PREFIX:-lk}.${MB_DOMAIN}"
    echo "WP-админ:  https://${MB_DOMAIN}/wp/wp-login.php  (wpadmin / $(cat "$DATA/secrets/wp_admin_password" 2>/dev/null || echo '?'))"
elif [ -n "${MB_DOMAIN:-}" ]; then
    echo "ЛК:        http://${MB_DOMAIN}  (HTTPS включи в GUI биллинга: ACME)"
else
    echo "ЛК:        http://${IP:-<IP>}"
fi
echo "Админ биллинга: ${ADMIN_LOGIN:-Admin} / ${ADMIN_PASSWORD:-?}"
echo "MySQL (публичный): ${IP:-<IP>}:3306  БД=mikrobill  пользователь=mikrobill  пароль=$DB_PASS"
echo "Данные:    $DATA  (mysql/ web/ data/ secrets/ acme/ cert/)"
echo "Сервисы:   systemctl status mikrobill mikrobill-setup mariadb apache2"
echo "Логи:      journalctl -u mikrobill -f; setup: $DATA/setup.log; Apache: /var/log/apache2/; MySQL: $DATA/mysql/*.err"
echo "Рестарт ядра: systemctl restart mikrobill (GUI биллинга делает это сам)"
echo "Повторный setup (ACME-retry и т.п.): systemctl restart mikrobill-setup"
echo "Бан/разбан: fail2ban-client set mikrobill banip <IP> | unbanip <IP>; то же для mikrobill-mysql"
echo
echo "ВАЛИДАЦИЯ fail2ban (обязательно, эмпирически): как в Docker-таргете —"
echo "  WP: неудачный вход → fail2ban-regex /var/log/apache2/mb-wp-ssl-access.log $FILTER_FILE (matched>0) → бан → unbanip."
echo "  MySQL: с ВНЕШНЕГО IP 3 неверных пароля → grep 'Access denied' $DATA/mysql/*.err → status → unbanip."
echo
echo "Обновление обвязки: скачай НОВЫЙ deploy-native.sh и запусти снова (модули re-fetch, данные живут)."
echo "Откат: bash undeploy-native.sh (--keep-data сохранит данные, --yes без вопросов)."
echo "==================================================================="
