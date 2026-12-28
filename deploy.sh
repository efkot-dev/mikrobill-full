#!/bin/bash
# ==============================================================================
# MikroBILL deploy для Debian 13 VPS (Docker Engine, host-network).
# Идемпотентен: повторный запуск не задаёт вопросов и не трогает данные.
# Интерактив только при первом создании (stdin должен быть tty).
# Обновление = скачать ЭТОТ скрипт заново и запустить (repull внутри).
#
# Блоки:
# 01. Константы, проверки окружения.
# 02. Пакеты и Docker.
# 03. daemon.json (iptables=false).
# 04. Каталоги данных, TZ.
# 05. Параметры: env контейнера / deploy.env / интерактив (только tty).
# 06. Образ и контейнер (run / repull / start).
# 07. nftables: точечная таблица policy accept.
# 08. fail2ban: два автономных jail (web + mysql), без [DEFAULT].
# 09. Проверки (не роняют скрипт).
# 10. ИТОГО.
# ==============================================================================
set -u

# ------------------------------------------------------------------------------
# 01. Константы, проверки окружения.
# ------------------------------------------------------------------------------
IMAGE="efkot/mikrobill-full:latest"
NAME="mikrobill"
DATA="/mikrobill-data"
MARKER="$DATA/deploy.env"
NFT_FILE="/etc/nftables.d/mikrobill.nft"
JAIL_WEB="/etc/fail2ban/jail.d/mikrobill.local"
JAIL_MYSQL="/etc/fail2ban/jail.d/mikrobill-mysql.local"
FILTER_FILE="/etc/fail2ban/filter.d/mikrobill.conf"
LOG_ACCESS="$DATA/logs/apache-access.log"
LOG_ERROR="$DATA/logs/apache-error.log"

die()  { echo "ОШИБКА: $*" >&2; exit 1; }
warn() { echo "ВНИМАНИЕ: $*" >&2; }

[ "$(id -u)" = "0" ] || die "запусти от root"

# Native-таргет взаимоисключающий: свои systemd units занимают порты и данные.
if [ -f /etc/systemd/system/mikrobill.service ]; then
    die "обнаружен native-таргет (mikrobill.service): сначала bash undeploy-native.sh --keep-data"
fi

# os-release sourced только в подоболочке: его NAME/VERSION не должны
# перетирать наши константы (NAME="Debian GNU/Linux" ломал docker run).
if [ -r /etc/os-release ]; then
    ( . /etc/os-release
      [ "${ID:-}" = "debian" ] && [ "${VERSION_ID:-}" = "13" ] ) \
      || warn "ожидался Debian 13, продолжаю на свой страх"
fi

# ------------------------------------------------------------------------------
# 02. Пакеты и Docker.
# БЕЗ --no-install-recommends: docker CLI приходит рекомендацией.
# ------------------------------------------------------------------------------
export DEBIAN_FRONTEND=noninteractive
apt-get update || die "apt-get update не удался"
apt-get install -y docker.io nftables fail2ban ca-certificates || die "установка пакетов не удалась"

# ------------------------------------------------------------------------------
# 03. daemon.json: фильтрация целиком на хосте.
# Чужой файл не перетираем: мержим через python3, иначе — инструкция вручную.
# ------------------------------------------------------------------------------
DJ=/etc/docker/daemon.json
DJ_CHANGED=0
if [ ! -f "$DJ" ]; then
    printf '{\n  "iptables": false,\n  "ip6tables": false\n}\n' > "$DJ"
    DJ_CHANGED=1
elif grep -q '"iptables"[[:space:]]*:[[:space:]]*false' "$DJ" \
  && grep -q '"ip6tables"[[:space:]]*:[[:space:]]*false' "$DJ"; then
    :
elif command -v python3 >/dev/null 2>&1; then
    cp -a "$DJ" "$DJ.bak.mikrobill"
    python3 - "$DJ" <<'PY' || die "не смог смержить daemon.json"
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["iptables"] = False
d["ip6tables"] = False
json.dump(d, open(p, "w"), indent=2)
PY
    DJ_CHANGED=1
else
    warn "в $DJ нет iptables=false, python3 отсутствует — допиши вручную: {\"iptables\": false, \"ip6tables\": false}"
fi

WAS_ACTIVE=$(systemctl is-active docker 2>/dev/null || true)
if [ "$DJ_CHANGED" = "1" ] && [ "$WAS_ACTIVE" = "active" ]; then
    warn "daemon.json изменён — restart docker (чужие контейнеры перезапустятся)"
    systemctl restart docker || die "docker не перезапустился"
fi
systemctl enable --now docker || die "docker не стартовал"

# ------------------------------------------------------------------------------
# 04. Каталоги данных, TZ.
# ------------------------------------------------------------------------------
mkdir -p "$DATA"/mysql "$DATA"/web "$DATA"/data "$DATA"/acme "$DATA"/cert \
         "$DATA"/logs "$DATA"/secrets "$DATA"/apache
HOST_TZ=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)

# ------------------------------------------------------------------------------
# 05. Параметры.
# Приоритет: env живого контейнера > deploy.env > интерактив (только tty).
# ------------------------------------------------------------------------------
ENV_ARGS=()
HAVE_CONTAINER=0
docker inspect "$NAME" >/dev/null 2>&1 && HAVE_CONTAINER=1

capture_env() {
    local kv
    while IFS= read -r kv; do
        case "$kv" in
            MB_VERSION=*|MB_DOMAIN=*|MB_LK_PREFIX=*|ENABLE_WP=*|ADMIN_LOGIN=*|ADMIN_PASSWORD=*|\
            DB_NAME=*|DB_USER=*|DB_PASSWORD=*|WP_ADMIN_USER=*|WP_ADMIN_PASS=*|WP_DB_PASS=*|\
            WP_ADMIN_NETWORKS=*|WEB_URL=*|CONTAINER_IP=*|CONTAINER_MASK=*|MB_LOCALE=*)
                ENV_ARGS+=(-e "$kv") ;;
        esac
    done < <(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" 2>/dev/null)
}

write_marker() {
    ( umask 077
      {
        printf 'MB_VERSION=%q\n'        "${MB_VERSION:-stable}"
        printf 'ENABLE_WP=%q\n'         "${ENABLE_WP:-0}"
        printf 'MB_DOMAIN=%q\n'         "${MB_DOMAIN:-}"
        printf 'MB_LK_PREFIX=%q\n'      "${MB_LK_PREFIX:-lk}"
        printf 'MB_LOCALE=%q\n'         "${MB_LOCALE:-ru_RU.UTF-8}"
        printf 'WEB_URL=%q\n'           "${WEB_URL:-}"
        printf 'ADMIN_LOGIN=%q\n'       "$ADMIN_LOGIN"
        printf 'ADMIN_PASSWORD=%q\n'    "$ADMIN_PASSWORD"
        printf 'WP_ADMIN_NETWORKS=%q\n' "${WP_ADMIN_NETWORKS:-}"
      } > "$MARKER" )
}

if [ "$HAVE_CONTAINER" = "1" ]; then
    capture_env
elif [ -s "$MARKER" ]; then
    # shellcheck disable=SC1090
    . "$MARKER"
    ENV_ARGS=(-e "MB_VERSION=${MB_VERSION:-stable}" -e "ENABLE_WP=${ENABLE_WP:-0}"
              -e "ADMIN_LOGIN=$ADMIN_LOGIN" -e "ADMIN_PASSWORD=$ADMIN_PASSWORD"
              -e "MB_LOCALE=${MB_LOCALE:-ru_RU.UTF-8}")
    [ -n "${MB_DOMAIN:-}" ] && ENV_ARGS+=(-e "MB_DOMAIN=$MB_DOMAIN")
    if [ "${ENABLE_WP:-0}" = "1" ]; then
        ENV_ARGS+=(-e "MB_LK_PREFIX=${MB_LK_PREFIX:-lk}" -e "WEB_URL=$WEB_URL")
        [ -n "${WP_ADMIN_NETWORKS:-}" ] && ENV_ARGS+=(-e "WP_ADMIN_NETWORKS=$WP_ADMIN_NETWORKS")
    fi
else
    [ -t 0 ] || die "первый запуск требует терминал: скачай файл и запусти (curl -fsSL -o deploy.sh <URL> && bash deploy.sh), не через curl | bash"

    read -r -p "Канал биллинга stable/beta [stable]: " MB_VERSION < /dev/tty
    MB_VERSION=${MB_VERSION:-stable}
    case "$MB_VERSION" in stable|beta) ;; *) die "канал должен быть stable или beta";; esac

    read -r -p "Локаль ядра, форматы дат/чисел [ru_RU.UTF-8]: " MB_LOCALE < /dev/tty
    MB_LOCALE=${MB_LOCALE:-ru_RU.UTF-8}
    printf '%s' "$MB_LOCALE" | grep -Eq '^[A-Za-z0-9_.-]+$' || die "некорректное имя локали (пример: ru_RU.UTF-8)"

    read -r -p "Домен (пусто = работа по IP, HTTPS делает ядро в GUI): " MB_DOMAIN < /dev/tty
    MB_DOMAIN=$(printf '%s' "$MB_DOMAIN" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
    if [ -n "$MB_DOMAIN" ]; then
        printf '%s' "$MB_DOMAIN" | grep -Eq '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' \
            || die "некорректный домен: $MB_DOMAIN"
        getent ahosts "$MB_DOMAIN" >/dev/null 2>&1 || warn "DNS: $MB_DOMAIN пока не резолвится — ACME повторится на следующем старте"
    fi

    read -r -p "Ставить WordPress-сайт? 0/1 [0]: " ENABLE_WP < /dev/tty
    ENABLE_WP=${ENABLE_WP:-0}
    case "$ENABLE_WP" in 0|1) ;; *) die "ENABLE_WP должен быть 0 или 1";; esac
    if [ "$ENABLE_WP" = "1" ] && [ -z "$MB_DOMAIN" ]; then
        die "WordPress требует домен (сертификат ACME). Перезапусти и укажи домен."
    fi

    MB_LK_PREFIX=lk
    WEB_URL=""
    WP_ADMIN_NETWORKS=""
    if [ "$ENABLE_WP" = "1" ]; then
        read -r -p "Префикс поддомена ЛК [lk]: " MB_LK_PREFIX < /dev/tty
        MB_LK_PREFIX=${MB_LK_PREFIX:-lk}
        printf '%s' "$MB_LK_PREFIX" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || die "некорректный префикс"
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

    ENV_ARGS=(-e "MB_VERSION=$MB_VERSION" -e "ENABLE_WP=$ENABLE_WP"
              -e "ADMIN_LOGIN=$ADMIN_LOGIN" -e "ADMIN_PASSWORD=$ADMIN_PASSWORD"
              -e "MB_LOCALE=$MB_LOCALE")
    [ -n "$MB_DOMAIN" ] && ENV_ARGS+=(-e "MB_DOMAIN=$MB_DOMAIN")
    if [ "$ENABLE_WP" = "1" ]; then
        ENV_ARGS+=(-e "MB_LK_PREFIX=$MB_LK_PREFIX" -e "WEB_URL=$WEB_URL")
        [ -n "$WP_ADMIN_NETWORKS" ] && ENV_ARGS+=(-e "WP_ADMIN_NETWORKS=$WP_ADMIN_NETWORKS")
    fi
fi

# Общие env. TZ берём свежий с хоста (TZ хоста = TZ контейнера).
ENV_ARGS+=(-e "TZ=$HOST_TZ" -e "MB_HOST_NETWORK=1")

# ------------------------------------------------------------------------------
# 06. Образ и контейнер.
# ------------------------------------------------------------------------------
if ! docker pull "$IMAGE"; then
    [ "$HAVE_CONTAINER" = "1" ] || die "не скачался образ $IMAGE"
    warn "pull не удался — работаю на текущем образе"
fi

run_container() {
    docker run -d --name "$NAME" \
        --network host \
        --restart unless-stopped \
        --stop-timeout 60 \
        --log-opt max-size=10m --log-opt max-file=3 \
        -v "$DATA:/mikrobill-data" \
        -v "$DATA/mysql:/var/lib/mysql" \
        -v "$DATA/web:/var/www/html" \
        -v "$DATA/data:/var/MikroBILL" \
        -v "$DATA/acme:/root/.acme.sh" \
        -v "$DATA/cert:/etc/apache2/cert" \
        "${ENV_ARGS[@]}" \
        "$IMAGE" || die "docker run не удался"
}

if [ "$HAVE_CONTAINER" = "1" ]; then
    CUR_ID=$(docker inspect --format '{{.Image}}' "$NAME" 2>/dev/null || true)
    NEW_ID=$(docker image inspect --format '{{.Id}}' "$IMAGE" 2>/dev/null || true)
    if [ -n "$NEW_ID" ] && [ "$CUR_ID" != "$NEW_ID" ]; then
        echo "Образ обновился — repull (пересоздание контейнера, данные на mount живут)"
        docker rm -f "$NAME" || die "не смог удалить старый контейнер"
        run_container
    else
        docker start "$NAME" >/dev/null 2>&1 || true
    fi
else
    for p in 80 443 7402 3306; do
        if timeout 2 bash -c "</dev/tcp/127.0.0.1/$p" 2>/dev/null; then
            warn "порт $p уже кем-то занят — контейнер может не подняться"
        fi
    done
    run_container
fi

# Маркер параметров обновляем из фактического env контейнера.
if docker inspect "$NAME" >/dev/null 2>&1; then
    MB_VERSION=""; ENABLE_WP=""; MB_DOMAIN=""; MB_LK_PREFIX=""; WEB_URL=""
    ADMIN_LOGIN=""; ADMIN_PASSWORD=""; WP_ADMIN_NETWORKS=""; MB_LOCALE=""
    while IFS= read -r kv; do
        case "$kv" in
            MB_VERSION=*) MB_VERSION=${kv#*=} ;;
            MB_LOCALE=*) MB_LOCALE=${kv#*=} ;;
            ENABLE_WP=*) ENABLE_WP=${kv#*=} ;;
            MB_DOMAIN=*) MB_DOMAIN=${kv#*=} ;;
            MB_LK_PREFIX=*) MB_LK_PREFIX=${kv#*=} ;;
            WEB_URL=*) WEB_URL=${kv#*=} ;;
            ADMIN_LOGIN=*) ADMIN_LOGIN=${kv#*=} ;;
            ADMIN_PASSWORD=*) ADMIN_PASSWORD=${kv#*=} ;;
            WP_ADMIN_NETWORKS=*) WP_ADMIN_NETWORKS=${kv#*=} ;;
        esac
    done < <(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$NAME" 2>/dev/null)
    [ -n "$ADMIN_LOGIN" ] && [ -n "$ADMIN_PASSWORD" ] && write_marker
fi

# ------------------------------------------------------------------------------
# 07. nftables: точечная таблица policy accept.
# 3306 публичный (MikroRemote), защита — rate-limit + fail2ban, не drop.
# iifname != "lo": локальные PHP->DB коннекты не должны попадать под лимит.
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
echo "nftables.service: $(systemctl is-enabled nftables 2>/dev/null || true) / $(systemctl is-active nftables 2>/dev/null || true)"

# ------------------------------------------------------------------------------
# 08. fail2ban: два автономных jail, без [DEFAULT].
# logpath обязан существовать до старта jail.
# ------------------------------------------------------------------------------
mkdir -p "$DATA/logs" /etc/fail2ban/jail.d /etc/fail2ban/filter.d
touch "$LOG_ACCESS" "$LOG_ERROR"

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
logpath = /mikrobill-data/logs/apache-access.log
maxretry = 5
findtime = 600
bantime = 3600
ignoreip = 127.0.0.1/8 ::1
banaction = nftables-multiport[blocktype=drop]
JAIL

# MySQL: штатный фильтр mysqld-auth, error-log лежит в datadir (на mount).
# log_warnings=2 по умолчанию -> Access denied пишется без правок конфига.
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

# Jail не поднимется без существующего logpath: ждём реальный .err от MariaDB.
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
# 09. Проверки (|| true: не роняем скрипт до аудита).
# ------------------------------------------------------------------------------
echo "--- проверки ---"
docker inspect --format 'network={{.HostConfig.NetworkMode}} status={{.State.Status}} restarts={{.RestartCount}} health={{.State.Health.Status}}' "$NAME" || true
for p in 80 443 7402 3306; do
    if timeout 3 bash -c "</dev/tcp/127.0.0.1/$p" 2>/dev/null; then echo "порт $p: OPEN"; else echo "порт $p: CLOSED (443 появится после выпуска серта; первый старт качает дистрибутивы)"; fi
done
HOST_OFF=$(date +%z)
C_OFF=$(docker exec "$NAME" date +%z 2>/dev/null || true)
[ "$HOST_OFF" = "$C_OFF" ] && echo "TZ: совпадает ($HOST_OFF)" || warn "TZ хоста=$HOST_OFF контейнера=${C_OFF:-?} — бан может не работать"
fail2ban-client status mikrobill || true
fail2ban-client status mikrobill-mysql || true
if [ -s "$LOG_ACCESS" ]; then
    fail2ban-regex "$LOG_ACCESS" "$FILTER_FILE" 2>/dev/null | tail -5 || true
fi

# ------------------------------------------------------------------------------
# 10. ИТОГО.
# ------------------------------------------------------------------------------
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[ -s "$DATA/secrets/admin_password" ] && ADMIN_PASSWORD=$(cat "$DATA/secrets/admin_password")
DB_PASS=$(cat "$DATA/secrets/db_password" 2>/dev/null || echo '?')
echo
echo "========================= ИТОГО ========================="
if [ -n "${MB_DOMAIN:-}" ] && [ "${ENABLE_WP:-0}" = "1" ]; then
    echo "Сайт:      https://${MB_DOMAIN}"
    echo "ЛК:        https://${MB_LK_PREFIX:-lk}.${MB_DOMAIN}"
    echo "WP-админ:  https://${MB_DOMAIN}/wp/wp-login.php  (wpadmin / $(cat "$DATA/secrets/wp_admin_password" 2>/dev/null || echo 'появится после первого старта'))"
elif [ -n "${MB_DOMAIN:-}" ]; then
    echo "ЛК:        http://${MB_DOMAIN}  (HTTPS включи в GUI биллинга: ACME)"
else
    echo "ЛК:        http://${IP:-<IP>}"
fi
echo "Админ биллинга: ${ADMIN_LOGIN:-Admin} / ${ADMIN_PASSWORD:-?}"
echo "MySQL (публичный): ${IP:-<IP>}:3306  БД=mikrobill  пользователь=mikrobill  пароль=$DB_PASS"
echo "  ходит MikroRemote с динамических IP; 3 неудачных входа/10мин = бан 1ч (разбан ниже)."
echo "Данные:    $DATA  (mysql/ web/ data/ secrets/ acme/ cert/)"
echo "Локаль ядра: ${MB_LOCALE:-ru_RU.UTF-8} (env MB_LOCALE; данные локалей зашиты в образ)"
echo "Логи:      $DATA/logs/apache-access.log, apache-error.log; MySQL: $DATA/mysql/*.err; старт: $DATA/entrypoint.log"
echo "Rate-limit: $NFT_FILE (60/мин burst 20, порты 80/443/7402/3306; после правки: nft -f $NFT_FILE)"
echo "Jail web:   $JAIL_WEB (5/600/3600); jail mysql: $JAIL_MYSQL (3/600/3600); после правки: fail2ban-client reload"
echo "Бан/разбан: fail2ban-client set mikrobill banip <IP> | unbanip <IP>; то же для mikrobill-mysql; статус: fail2ban-client status <jail>"
echo "Пользователи: биллинг — в GUI админки; WP — в админке WP."
echo "Cron внутри контейнера работает как на ROS (acme-renewal + wp-cron */15) — осознанное отступление от брифинга."
echo
echo "ВАЛИДАЦИЯ fail2ban (обязательно, эмпирически):"
echo "  WP: один неудачный вход в wp-admin → grep 'POST' $LOG_ACCESS | tail →"
echo "      fail2ban-regex $LOG_ACCESS $FILTER_FILE (matched>0) → довеси до 5 → status → unbanip свой IP."
echo "  MySQL: с ВНЕШНЕГО IP (не с хоста — loopback в ignoreip) 3 раза неверный пароль →"
echo "      grep 'Access denied' $DATA/mysql/*.err → fail2ban-regex <файл.err> /etc/fail2ban/filter.d/mysqld-auth.conf →"
echo "      status mikrobill-mysql → unbanip свой IP."
echo
echo "Обновление: скачай НОВЫЙ deploy.sh и запусти снова (repull внутри). Образ и скрипт обновляются вместе."
echo "Откат: bash undeploy.sh (--keep-data сохранит данные, --yes без вопросов)."
echo "==========================================================="
