#!/bin/bash

# ==============================================================================
# 05-web.sh
#
# Apache + опциональный WordPress (ENABLE_WP=1).
# Логика перенесена из legacy wp-setup.sh (сам wp-setup.sh в образ не входит).
#
# Принципы:
# - модуль source-ится: ошибки WordPress не должны ронять контейнер;
# - всё оффлайн из /opt/wp-installers, в рантайме ничего не скачивается;
# - сертификат выпускает ядро MikroBILL, мы только читаем его файлы;
# - подхват сертификата - при старте контейнера (рестарт после выдачи SAN);
# - Listen 443 принадлежит ядру (https.conf), мы его не пишем;
# - наш Apache-конфиг - один файл на диске + одна строка IncludeOptional;
# - миграций со старых релизов нет: обновление = repull + повторный setup.rsc.
# - домены извне не задаются: источник - SAN сертификата ядра
#   (первое имя = ЛК, из остальных берём первую www/apex-семью);
# - без мультидоменного сертификата WordPress не обслуживается (режим PORT удалён);
# - ENABLE_WP=0 - килл-свитч, иначе авто по сертификату;
#
# Блоки:
# 01. Запуск Apache.
# 02. Выход, если WordPress выключен.
# 03. Пути и переменные.
# 04. Служебные функции.
# 05. Секреты и база данных WordPress.
# 06. Сертификат ядра и проверка SAN.
# 07. Режим, базовый URL, сеть админки.
# 08. Apache: глобальный hardening и vhosts.
# 09. Установка и обновление WordPress.
# 10. Основной сценарий.
# ==============================================================================

# ------------------------------------------------------------------------------
# 01. Apache будет запущен после всех проверок в блоке 10.
# ------------------------------------------------------------------------------
log "Apache will be started after config validation (block 10)"

# ------------------------------------------------------------------------------
# 02. WordPress включается автоматически по сертификату (блок 07).
#     ENABLE_WP=0 — явный запрет (килл-свитч), остальное — авто.
# ------------------------------------------------------------------------------
if [ "${ENABLE_WP:-1}" = "0" ]; then
    echo "[wp] ENABLE_WP=0 - WordPress disabled by kill-switch"
    return 0 2>/dev/null || exit 0
fi

# ------------------------------------------------------------------------------
# 03. Пути и переменные.
#
# WP_DIR физически лежит в /mikrobill-data/web/wp: /var/www/html bind-монтируется
# из /mikrobill-data/web (модуль 02). Сертификаты ядра - /etc/apache2/cert,
# bind на /mikrobill-data/cert.
# ------------------------------------------------------------------------------
WP_INSTALLERS="${WP_INSTALLERS:-/opt/wp-installers}"

if [ ! -d "$WP_INSTALLERS" ] && [ -d /mikrobill-data/wp-installers ]; then
    WP_INSTALLERS=/mikrobill-data/wp-installers
fi

WP_DATA="${WP_DATA:-/mikrobill-data/web/wp}"
WP_DIR="${WP_DIR:-/var/www/html/wp}"

WP_DB_NAME="${WP_DB_NAME:-${DB_NAME:-mikrobill}_wp}"
WP_DB_USER="${WP_DB_USER:-${DB_USER:-mikrobill}_wp}"
WP_ADMIN_USER="${WP_ADMIN_USER:-wpadmin}"
WP_TITLE="${WP_TITLE:-MikroBILL Site}"

WP_ADMIN_NETWORKS="${WP_ADMIN_NETWORKS:-}"

MB_APACHE_DIR="${MB_APACHE_DIR:-/mikrobill-data/apache}"
MB_APACHE_CONF="${MB_APACHE_DIR}/mb-wp.conf"
WP_LOG="${WP_LOG:-/mikrobill-data/wp.log}"
WP_STATE="${WP_DATA}/.wp_state"
ACME_HINT_FILE="${ACME_HINT_FILE:-/mikrobill-data/acme-cmd.txt}"

export WP_CLI_DISABLE_AUTO_CHECK_UPDATE=1

mkdir -p "$WP_DATA" "$WP_DIR" "$SECRET_DIR" "$MB_APACHE_DIR" \
         "${WEB_DIR}/.well-known/acme-challenge"

# ------------------------------------------------------------------------------
# 04. Служебные функции.
# ------------------------------------------------------------------------------
log() {
    local m
    m="$(date '+%Y-%m-%d %H:%M:%S') [wp] $*"
    echo "$m"
    echo "$m" >> "$WP_LOG" 2>/dev/null || true
}

err() {
    local m
    m="$(date '+%Y-%m-%d %H:%M:%S') [wp][error] $*"
    echo "$m" >&2
    echo "$m" >> "$WP_LOG" 2>/dev/null || true
}

if ! declare -F sql_escape >/dev/null 2>&1; then
    sql_escape() { printf '%s' "$1" | sed "s/'/''/g"; }
fi

WPCLI() { wp --allow-root --path="$WP_DIR" "$@"; }

apache_running() {
    pidof apache2 >/dev/null 2>&1 || pgrep -x apache2 >/dev/null 2>&1
}

# Сколько активных (не закомментированных) Listen на порт во всём /etc/apache2.
# -R: sites-enabled и conf-enabled состоят из симлинков.
# Комментарии не матчатся якорем ^[[:space:]]*Listen.
mb_listen_count() {
    grep -RhE "^[[:space:]]*Listen[[:space:]]+([^[:space:]]*:)?$1([[:space:]]|$)" \
        /etc/apache2 2>/dev/null | wc -l | tr -d ' '
}

# Сеть из "ip/префикс": 192.168.88.10/24 -> 192.168.88.0/24
calc_service_net() {
    local cidr="$1" ip prefix o1 o2 o3 o4 ipint mask net
    ip=${cidr%/*}; prefix=${cidr#*/}
    IFS=. read -r o1 o2 o3 o4 <<<"$ip"
    ipint=$(( (o1<<24) + (o2<<16) + (o3<<8) + o4 ))
    mask=$(( (0xFFFFFFFF << (32-prefix)) & 0xFFFFFFFF ))
    net=$(( ipint & mask ))
    echo "$(( (net>>24)&255 )).$(( (net>>16)&255 )).$(( (net>>8)&255 )).$(( net&255 ))/$prefix"
}

wp_check_required_binaries() {
    local b missing=0
    for b in wp unzip openssl mysql; do
        if ! command -v "$b" >/dev/null 2>&1; then
            err "required binary not found: $b"
            missing=1
        fi
    done
    return "$missing"
}

wp_check_installer_bundle() {
    if [ ! -f "$WP_INSTALLERS/wordpress-ru_RU.zip" ]; then
        err "WordPress core archive not found: $WP_INSTALLERS/wordpress-ru_RU.zip"
        return 1
    fi
    return 0
}

wp_bundle_hash() {
    if [ -f "$WP_INSTALLERS/BUNDLE_HASH" ]; then
        cat "$WP_INSTALLERS/BUNDLE_HASH"
        return 0
    fi
    if [ -f "$WP_INSTALLERS/manifest.json" ] && command -v jq >/dev/null 2>&1; then
        jq -r '.bundle_hash // "unknown"' "$WP_INSTALLERS/manifest.json"
        return 0
    fi
    echo "unknown"
}
apache_running() {
    pidof apache2 >/dev/null 2>&1 || pgrep -x apache2 >/dev/null 2>&1
}

# ------------------------------------------------------------------------------
# 05. Секреты и база данных WordPress.
# ------------------------------------------------------------------------------
if [ -n "${WP_DB_PASS:-}" ]; then
    printf '%s' "$WP_DB_PASS" > "$SECRET_DIR/wp_db_password"
fi
if [ ! -s "$SECRET_DIR/wp_db_password" ]; then
    openssl rand -hex 16 > "$SECRET_DIR/wp_db_password"
fi
WP_DB_PASS=$(cat "$SECRET_DIR/wp_db_password")
chmod 600 "$SECRET_DIR/wp_db_password"

if [ -n "${WP_ADMIN_PASS:-}" ]; then
    printf '%s' "$WP_ADMIN_PASS" > "$SECRET_DIR/wp_admin_password"
fi
if [ ! -s "$SECRET_DIR/wp_admin_password" ]; then
    openssl rand -hex 12 > "$SECRET_DIR/wp_admin_password"
fi
WP_ADMIN_PASS=$(cat "$SECRET_DIR/wp_admin_password")
chmod 600 "$SECRET_DIR/wp_admin_password"

wp_ensure_database() {
    local re='^[A-Za-z0-9_]+$' n u p

    if [[ ! "$WP_DB_NAME" =~ $re || ! "$WP_DB_USER" =~ $re ]]; then
        err "bad WP_DB_NAME/WP_DB_USER (allowed: A-Za-z0-9_)"
        return 1
    fi

    n=$(sql_escape "$WP_DB_NAME")
    u=$(sql_escape "$WP_DB_USER")
    p=$(sql_escape "$WP_DB_PASS")

    mysql -uroot <<SQL || { err "cannot create WordPress database/user"; return 1; }
CREATE DATABASE IF NOT EXISTS \`${n}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${u}'@'localhost' IDENTIFIED BY '${p}';
ALTER USER '${u}'@'localhost' IDENTIFIED BY '${p}';
GRANT ALL PRIVILEGES ON \`${n}\`.* TO '${u}'@'localhost';
REVOKE FILE ON *.* FROM '${u}'@'localhost';
CREATE USER IF NOT EXISTS '${u}'@'127.0.0.1' IDENTIFIED BY '${p}';
ALTER USER '${u}'@'127.0.0.1' IDENTIFIED BY '${p}';
GRANT ALL PRIVILEGES ON \`${n}\`.* TO '${u}'@'127.0.0.1';
REVOKE FILE ON *.* FROM '${u}'@'127.0.0.1';
FLUSH PRIVILEGES;
SQL
    return 0
}

# ------------------------------------------------------------------------------
# 06. Сертификат ядра и проверка SAN.
#
# Ядро выпускает серт через acme и кладёт его в /etc/apache2/cert.
# Мы не выпускаем и не продлеваем ничего, только читаем.
# ------------------------------------------------------------------------------
WP_SSL_DIR="${WP_SSL_DIR:-/etc/apache2/cert}"
WP_SSL_CERT="${WP_SSL_CERT:-${WP_SSL_DIR}/mikrobill.crt}"
WP_SSL_KEY="${WP_SSL_KEY:-${WP_SSL_DIR}/mikrobill.key}"
WP_SSL_CHAIN="${WP_SSL_CHAIN:-${WP_SSL_DIR}/mikrobill.chain}"

wp_resolve_cert() {
    [ -s "$WP_SSL_CERT" ] && [ -s "$WP_SSL_KEY" ] || { WP_SSL_CHAIN=""; return 1; }
    [ -s "$WP_SSL_CHAIN" ] || WP_SSL_CHAIN=""

    # Ключ обязан соответствовать сертификату.
    local cert_pub key_pub
    cert_pub=$(openssl x509 -in "$WP_SSL_CERT" -noout -pubkey 2>/dev/null)
    key_pub=$(openssl pkey -in "$WP_SSL_KEY" -pubout 2>/dev/null)
    if [ -z "$cert_pub" ] || [ "$cert_pub" != "$key_pub" ]; then
        WP_SSL_CHAIN=""
        return 1
    fi

    log "core certificate: $WP_SSL_CERT (chain: ${WP_SSL_CHAIN:-none})"
    return 0
}

# Покрыто ли имя сертификатом (SAN). Wildcard *.X покрывает поддомены
# (в т.ч. www.X), но НЕ покрывает сам apex X.
wp_cert_has_name() {
    local name san
    name=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    san=$(openssl x509 -in "$WP_SSL_CERT" -noout -ext subjectAltName 2>/dev/null)
    if [ -z "$san" ]; then
        san=$(openssl x509 -in "$WP_SSL_CERT" -noout -text 2>/dev/null \
              | grep -A1 'Subject Alternative Name')
    fi
    san=$(printf '%s' "$san" | tr 'A-Z' 'a-z' | tr -d ' ')
    case "$san" in *"dns:${name}"*) return 0;; esac
    case "$name" in
        www.*)
            case "$san" in *"dns:*.${name#www.}"*) return 0;; esac
            ;;
    esac
    return 1
}

# Все DNS-имена из SAN в порядке выдачи, нижний регистр.
wp_list_san() {
    openssl x509 -in "$WP_SSL_CERT" -noout -ext subjectAltName 2>/dev/null \
        | tr ',' '\n' \
        | grep -oiP '(?<=dns:)[^,\s]+' \
        | tr 'A-Z' 'a-z'
}

# Истёк ли сертификат: 0 = истёк, 1 = действителен.
wp_cert_expired() {
    openssl x509 -in "$WP_SSL_CERT" -noout -checkend 0 >/dev/null 2>&1 && return 1
    return 0
}

# ------------------------------------------------------------------------------
# 07. Выбор домена из сертификата, базовый URL, сеть админки.
#
# Домены не задаются извне: источник — сертификат ядра. Первое имя в SAN
# всегда принадлежит ЛК (первый -d в acme-строке ядра). Из остальных имён
# берём первую www/apex-семью:
#   - покрыты и www.X, и X -> канонический www.X + редирект с apex;
#   - покрыт только www.X  -> www.X без редиректа;
#   - покрыт только X      -> канонический X;
#   - wildcard *.X покрывает www.X, но не сам X.
# Нет подходящей семьи — WordPress не обслуживается (мягкий выход).
# ------------------------------------------------------------------------------

# 01. IP/префикс определены в 00-common.sh (в ROS это veth-интерфейс роутера).
log "container address: ${CONTAINER_IP:-unknown}/${CONTAINER_MASK:-unknown} (iface: ${MB_IFACE:-unknown})"

# 02. Сеть для ограничения админки.
REQ_IP=""
if [ -n "${CONTAINER_IP:-}" ]; then
    REQ_IP=$(calc_service_net "${CONTAINER_IP}/${CONTAINER_MASK}")
fi
if [ -n "$WP_ADMIN_NETWORKS" ]; then
    REQ_IP="$REQ_IP $(printf '%s' "$WP_ADMIN_NETWORKS" | tr ',' ' ' | tr -s ' ')"
fi
REQ_IP=$(printf '%s' "$REQ_IP" | sed 's/^ *//;s/ *$//')

# 03. Сертификат: наличие, соответствие ключа, срок.
WP_MODE=name
WP_CERT=0
APEX=""
WP_DOMAIN=""
LK_DOMAIN=""

if ! wp_resolve_cert; then
    log "no valid core certificate (missing files or key mismatch) - WordPress not served"
    log "hint: issue the certificate in MikroBILL GUI, first -d = LK domain, then -d www.<domain> -d <domain>"
    return 0 2>/dev/null || exit 0
fi

if wp_cert_expired; then
    log "WARNING: certificate is expired - serving it anyway, renew via MikroBILL GUI"
fi

# 04. Разбор SAN и выбор домена для WordPress.
SAN_LIST=$(wp_list_san)
if [ -z "$SAN_LIST" ]; then
    log "certificate has no DNS names - WordPress not served"
    return 0 2>/dev/null || exit 0
fi

LK_DOMAIN=$(printf '%s\n' "$SAN_LIST" | head -1)

_seen_families=""
while IFS= read -r _name; do
    [ -n "$_name" ] || continue
    [ "$_name" = "$LK_DOMAIN" ] && continue

    case "$_name" in
        www.*) _apex="${_name#www.}"; _www="$_name" ;;
        \*.*)  _apex="${_name#*.}";  _www="www.$_apex" ;;
        *)     _apex="$_name";       _www="www.$_name" ;;
    esac

    # Повторное имя той же семьи (например, и www.X, и X) — без отдельного лога.
    case " $_seen_families " in
        *" $_apex "*) continue ;;
    esac

    # Уже выбрана другая семья — по договорённости берём первую по порядку.
    if [ -n "$WP_DOMAIN" ]; then
        log "SAN ignored (family selected first): $_name"
        continue
    fi

    _seen_families="$_seen_families $_apex"

    if wp_cert_has_name "$_www" && wp_cert_has_name "$_apex"; then
        WP_DOMAIN="$_www"
        APEX="$_apex"
    elif wp_cert_has_name "$_www"; then
        WP_DOMAIN="$_www"
    elif wp_cert_has_name "$_apex"; then
        WP_DOMAIN="$_apex"
    fi
done <<EOF
$SAN_LIST
EOF

if [ -z "$WP_DOMAIN" ]; then
    log "certificate covers only '$LK_DOMAIN' (LK) - WordPress not served"
    log "hint: add -d www.<domain> -d <domain> to the ACME line in MikroBILL GUI, reissue, restart container"
    return 0 2>/dev/null || exit 0
fi

WP_CERT=1
WP_BASE_URL="https://${WP_DOMAIN}"
WP_ADMIN_EMAIL="${WP_ADMIN_EMAIL:-admin@${WP_DOMAIN#www.}}"

log "certificate SAN: $(printf '%s\n' "$SAN_LIST" | tr '\n' ' ' | sed 's/ $//')"
log "LK domain: $LK_DOMAIN"

# ------------------------------------------------------------------------------
# 08. Apache: глобальный hardening и vhosts.
#
# Listen 443 НЕ пишем: им владеет ядро (https.conf), а на свежем образе его
# даёт ports.conf. Дубликат Listen роняет Apache на bind, поэтому только warn.
#
# Hardening и Require ip - в глобальном scope: WP_DIR внутри WEB_DIR, и через
# дефолтный vhost ядра путь /wp/... обходил бы ограничение по сети.
# ------------------------------------------------------------------------------
mb_global_block() {
    cat <<EOF
<IfModule php_module>
    <Directory ${WP_DIR}/wp-content/uploads>
        php_admin_flag engine off
        <FilesMatch "\.php\$">
            Require all denied
        </FilesMatch>
    </Directory>
    <Directory ${WP_DIR}/wp-includes>
        php_admin_flag engine off
        <FilesMatch "\.php\$">
            Require all denied
        </FilesMatch>
    </Directory>
</IfModule>
<FilesMatch "^(wp-config\.php|\.htaccess|\.user\.ini)">
    Require all denied
</FilesMatch>
<LocationMatch "^/(wp/)?xmlrpc\.php">
    Require all denied
</LocationMatch>
EOF

    if [ -n "$REQ_IP" ]; then
        cat <<EOF
<LocationMatch "^/(wp/)?wp-login\.php">
    Require ip ${REQ_IP}
</LocationMatch>
<LocationMatch "^/(wp/)?wp-admin/(?!admin-ajax\.php|admin-post\.php)">
    Require ip ${REQ_IP}
</LocationMatch>
EOF
    else
        echo "# admin network unknown: wp-admin/wp-login are NOT restricted"
    fi
}

# HTTP-01: ядро валидирует через --webroot WEB_DIR, поэтому challenge отдаём
# оттуда и в WP-vhost, и в apex-редиректе.
mb_acme_block() {
    cat <<EOF
    Alias /.well-known/acme-challenge/ ${WEB_DIR}/.well-known/acme-challenge/
    <Directory ${WEB_DIR}/.well-known/acme-challenge>
        Options None
        AllowOverride None
        Require all granted
    </Directory>
EOF
}

mb_docroot_block() {
    cat <<EOF
    DocumentRoot ${WP_DIR}
    <Directory ${WP_DIR}>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
EOF
}

# Параметры как в https.conf ядра.
mb_ssl_block() {
    cat <<EOF
    SSLEngine on
    SSLProtocol all -SSLv2 -SSLv3 -TLSv1 -TLSv1.1
    SSLCipherSuite HIGH:!aNULL:!MD5:!3DES:!CAMELLIA:!DSS:!DH
    SSLHonorCipherOrder on
    SSLCertificateFile "${WP_SSL_CERT}"
    SSLCertificateKeyFile "${WP_SSL_KEY}"
EOF
    [ -n "$WP_SSL_CHAIN" ] && printf '    SSLCertificateChainFile "%s"\n' "$WP_SSL_CHAIN"
}

mb_logs_block() {
    cat <<EOF
    ErrorLog \${APACHE_LOG_DIR}/mb-$1-error.log
    CustomLog \${APACHE_LOG_DIR}/mb-$1-access.log combined
EOF
}

wp_write_apache() {
    local n443

    {
        echo "# MikroBILL WordPress - generated by modules/05-web.sh, do not edit"
        echo "# domain=${WP_DOMAIN} apex=${APEX:-none} lk=${LK_DOMAIN:-unknown}"
        mb_global_block

        # --- 80: основной домен ---
        echo "<VirtualHost *:80>"
        echo "    ServerName ${WP_DOMAIN}"
        mb_acme_block
        cat <<EOF
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
EOF
        mb_logs_block wp-http
        echo "</VirtualHost>"

        # --- 80: apex -> основной домен ---
        if [ -n "$APEX" ]; then
            cat <<EOF
<VirtualHost *:80>
    ServerName ${APEX}
$(mb_acme_block)
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block wp-apex)
</VirtualHost>
EOF
        fi

        # --- 443: форма адреса как у ядра (0.0.0.0:443) ---
        n443=$(mb_listen_count 443)
        if [ "$n443" = 0 ]; then
            echo "# WARNING: no active Listen 443 found - core https.conf missing?"
        elif [ "$n443" != 1 ]; then
            echo "# WARNING: $n443 active Listen 443 directives - Apache may fail to bind"
        fi

        cat <<EOF
<IfModule mod_ssl.c>
# Catch-all: наши vhosts читаются раньше https.conf ядра, поэтому непопавший
# Host на 443 должен отдавать web ядра, а не WordPress.
<VirtualHost 0.0.0.0:443>
    ServerName mb-default.invalid
$(mb_ssl_block)
    DocumentRoot ${WEB_DIR}
    <Directory ${WEB_DIR}>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
$(mb_acme_block)
$(mb_logs_block wp-default)
</VirtualHost>
<VirtualHost 0.0.0.0:443>
    ServerName ${WP_DOMAIN}
$(mb_ssl_block)
$(mb_acme_block)
$(mb_docroot_block)
$(mb_logs_block wp-ssl)
</VirtualHost>
EOF

        if [ -n "$APEX" ]; then
            cat <<EOF
<VirtualHost 0.0.0.0:443>
    ServerName ${APEX}
$(mb_ssl_block)
    RewriteEngine On
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block wp-apex-ssl)
</VirtualHost>
EOF
        fi
        echo "</IfModule>"
    } > "$MB_APACHE_CONF"
}

wp_apache_apply() {
    local out i f

    # Одна строка Include на весь наш конфиг; IncludeOptional - чтобы Apache
    # не падал, когда файла нет (WP выключен, диск не смонтирован).
    if ! grep -qF "IncludeOptional ${MB_APACHE_DIR}/" /etc/apache2/apache2.conf 2>/dev/null; then
        printf '\n# MikroBILL WordPress (modules/05-web.sh)\nIncludeOptional %s/*.conf\n' \
            "$MB_APACHE_DIR" >> /etc/apache2/apache2.conf
        log "IncludeOptional added to apache2.conf"
    fi

    wp_write_apache

    if ! out=$(apachectl configtest 2>&1); then
        err "Apache configtest failed, disabling WP snippet to keep billing web alive:"
        printf '%s\n' "$out" >&2
        # apache2.conf ядра содержит plain Include https.conf / admin.conf:
        # отсутствие любого из них роняет Apache независимо от нас.
        for f in /etc/apache2/https.conf /etc/apache2/admin.conf; do
            [ -f "$f" ] || err "missing core config: $f (plain Include in apache2.conf)"
        done
        mv -f "$MB_APACHE_CONF" "${MB_APACHE_CONF}.bad" 2>/dev/null || true
        apachectl configtest >/dev/null 2>&1 || err "Apache config still broken after disabling WP snippet"
    fi

    # graceful, а не restart: restart гонится со старым мастером за :80.
    for i in 1 2 3; do
        if apache_running; then
            out=$(apachectl graceful 2>&1) && break
        else
            out=$(apachectl start 2>&1) && break
        fi
        err "Apache apply attempt $i failed: $out"
        sleep 2
    done

    if ! apache_running; then
        err "Apache is NOT running after apply"
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 09. Установка и обновление WordPress.
# ------------------------------------------------------------------------------
build_extra_php() {
    local k
    printf "define('FS_METHOD','direct');\n"
    printf "define('DISALLOW_FILE_EDIT',true);\n"
    printf "define('WP_AUTO_UPDATE_CORE',false);\n"
    printf "define('AUTOMATIC_UPDATER_DISABLED',true);\n"
    printf "define('WP_DEBUG',false);\n"
    printf "define('WP_MEMORY_LIMIT','256M');\n"
    printf "define('WP_MAX_MEMORY_LIMIT','512M');\n"
    for k in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
        printf "define('%s','%s');\n" "$k" "$(openssl rand -base64 48)"
    done
}

ensure_page() {
    local slug="$1" title="$2" content="$3" id
    id=$(WPCLI post list --post_type=page --name="$slug" --field=ID 2>/dev/null | head -1)
    if [ -z "$id" ]; then
        id=$(WPCLI post create --post_type=page --post_status=publish \
             --post_title="$title" --post_name="$slug" --post_content="$content" --porcelain)
    fi
    printf '%s' "$id"
}

wp_create_pages() {
    local home_id
    home_id=$(ensure_page home "Главная" "<!-- wp:paragraph --><p>Добро пожаловать на сайт оператора связи. Отредактируйте эту страницу в админке.</p><!-- /wp:paragraph -->")
    ensure_page tariffs "Тарифы" "<!-- wp:paragraph --><p>Здесь разместите описание тарифов.</p><!-- /wp:paragraph -->" >/dev/null
    ensure_page contacts "Контакты" "<!-- wp:paragraph --><p>Телефон, e-mail, адрес и форму обратной связи добавьте здесь.</p><!-- /wp:paragraph -->" >/dev/null
    ensure_page privacy "Политика обработки персональных данных" "<!-- wp:paragraph --><p>Разместите текст политики обработки персональных данных.</p><!-- /wp:paragraph -->" >/dev/null
    if [ -n "$home_id" ]; then
        WPCLI option update show_on_front page >/dev/null
        WPCLI option update page_on_front "$home_id" >/dev/null
    fi
}

# Меню со ссылкой на личный кабинет (первое имя в SAN = ЛК).
# Идемпотентно: меню и ссылка не дублируются при повторных стартах.
wp_create_menu() {
    local mid lk_url
    [ -n "${LK_DOMAIN:-}" ] || return 0
    lk_url="https://${LK_DOMAIN}"

    mid=$(WPCLI menu list --name=Main --field=term_id 2>/dev/null | head -1)
    if [ -z "$mid" ]; then
        mid=$(WPCLI menu create Main --porcelain 2>/dev/null)
        if [ -z "$mid" ]; then
            err "cannot create menu 'Main'"
            return 1
        fi
    fi

    if ! WPCLI menu item list "$mid" --field=url 2>/dev/null | grep -qxF "$lk_url"; then
        WPCLI menu item add-custom "$mid" "Личный кабинет" "$lk_url" >/dev/null 2>&1 || {
            err "cannot add LK menu item"; return 1; }
    fi

    # Не все темы регистрируют локацию primary — тогда меню остаётся без локации.
    WPCLI menu location assign "$mid" primary >/dev/null 2>&1 \
        || log "theme has no 'primary' menu location - menu left unassigned"

    return 0
}

wp_disable_autoupdates() {
    local p
    for p in $(WPCLI plugin list --field=name 2>/dev/null); do
        WPCLI plugin auto-updates disable "$p" >/dev/null 2>&1 || true
    done
    for p in $(WPCLI theme list --field=name 2>/dev/null); do
        WPCLI theme auto-updates disable "$p" >/dev/null 2>&1 || true
    done
}

wp_install_plugins() {
    local p
    if [ ! -f "$WP_INSTALLERS/kadence.zip" ]; then
        err "theme archive not found: $WP_INSTALLERS/kadence.zip"
        return 1
    fi
    WPCLI theme install "$WP_INSTALLERS/kadence.zip" --activate --force || {
        err "theme install failed: kadence"; return 1; }

    for p in kadence-blocks fluentform fluent-smtp limit-login-attempts-reloaded updraftplus; do
        if [ ! -f "$WP_INSTALLERS/$p.zip" ]; then
            err "plugin archive not found: $WP_INSTALLERS/$p.zip"
            return 1
        fi
        WPCLI plugin install "$WP_INSTALLERS/$p.zip" --activate --force || {
            err "plugin install failed: $p"; return 1; }
    done

    mkdir -p "$WP_DIR/wp-content/mu-plugins"
    if [ ! -f "$WP_INSTALLERS/mu-plugins/mikrobill-guard.php" ]; then
        err "mu-plugin not found: $WP_INSTALLERS/mu-plugins/mikrobill-guard.php"
        return 1
    fi
    cp -f "$WP_INSTALLERS/mu-plugins/mikrobill-guard.php" \
          "$WP_DIR/wp-content/mu-plugins/mikrobill-guard.php" || {
        err "cannot install mu-plugin"; return 1; }
    return 0
}

wp_write_htaccess() {
    cat > "$WP_DIR/.htaccess" <<'EOF'
# BEGIN WordPress
<IfModule mod_rewrite.c>
RewriteEngine On
RewriteRule .* - [E=HTTP_AUTHORIZATION:%{HTTP:Authorization}]
RewriteBase /
RewriteRule ^index\.php$ - [L]
RewriteCond %{REQUEST_FILENAME} !-f
RewriteCond %{REQUEST_FILENAME} !-d
RewriteRule . /index.php [L]
</IfModule>
# END WordPress
EOF
    chown www-data:www-data "$WP_DIR/.htaccess" 2>/dev/null || true
    chmod 644 "$WP_DIR/.htaccess"
}

wp_perms() {
    chown -R www-data:www-data "$WP_DIR" 2>/dev/null || true
    find "$WP_DIR" -type d -exec chmod 755 {} + 2>/dev/null || true
    find "$WP_DIR" -type f -exec chmod 644 {} + 2>/dev/null || true
    [ -f "$WP_DIR/wp-config.php" ] && chmod 640 "$WP_DIR/wp-config.php"
    return 0
}

# Адрес меняет только entrypoint: guard запрещает siteurl/home из админки.
wp_set_urls() {
    local base="$1" cur
    [ -f "$WP_DIR/wp-config.php" ] || return 0
    cur=$(WPCLI option get siteurl 2>/dev/null)
    [ -n "$cur" ] || return 0
    [ "$cur" = "$base" ] && return 0

    # Не понижаем работающий https, если сертификата сейчас нет.
    case "$cur" in
        https://*)
            if [ "$WP_CERT" != 1 ]; then
                err "siteurl is https but certificate is missing - keeping $cur"
                return 0
            fi
            ;;
    esac

    WPCLI option update siteurl "$base" >/dev/null 2>&1 || true
    WPCLI option update home "$base" >/dev/null 2>&1 || true
    log "WP URLs -> $base"
    return 0
}

wp_first_install() {
    local prefix extra
    log "first run: installing WordPress offline (base=$WP_BASE_URL)"

    rm -rf /tmp/wp-core; mkdir -p /tmp/wp-core
    unzip -qo "$WP_INSTALLERS/wordpress-ru_RU.zip" -d /tmp/wp-core || { err "core unzip failed"; return 1; }
    cp -a /tmp/wp-core/wordpress/. "$WP_DIR/" || { err "cannot copy core to $WP_DIR"; return 1; }
    rm -rf /tmp/wp-core

    prefix="mbwp_$(openssl rand -hex 3)_"
    extra=$(build_extra_php)

    WPCLI config create \
        --dbname="$WP_DB_NAME" --dbuser="$WP_DB_USER" --dbpass="$WP_DB_PASS" \
        --dbhost=localhost --dbcharset=utf8mb4 --dbcollate=utf8mb4_unicode_ci \
        --dbprefix="$prefix" --skip-salts --extra-php="$extra" --force || {
        err "config create failed"; return 1; }

    WPCLI core install \
        --url="$WP_BASE_URL" --title="$WP_TITLE" \
        --admin_user="$WP_ADMIN_USER" --admin_password="$WP_ADMIN_PASS" \
        --admin_email="$WP_ADMIN_EMAIL" --skip-email || {
        err "core install failed"; return 1; }

    WPCLI language core activate ru_RU >/dev/null 2>&1 || true
    wp_install_plugins || return 1
    wp_create_pages
    WPCLI rewrite structure '/%postname%/' >/dev/null
    wp_write_htaccess
    wp_disable_autoupdates
    wp_perms

    log "WordPress installed. Admin: $WP_ADMIN_USER, e-mail: $WP_ADMIN_EMAIL"
    log "passwords: $SECRET_DIR/wp_admin_password, $SECRET_DIR/wp_db_password"
    return 0
}

wp_upgrade() {
    log "WP-bundle changed: applying offline upgrade"
    WPCLI core update "$WP_INSTALLERS/wordpress-ru_RU.zip" --force || { err "core update failed"; return 1; }
    WPCLI core update-db || { err "core update-db failed"; return 1; }
    wp_install_plugins || return 1
    WPCLI rewrite flush >/dev/null
    wp_write_htaccess
    wp_disable_autoupdates
    wp_perms
    log "WordPress upgraded offline"
    return 0
}

# ------------------------------------------------------------------------------
# 10. Основной сценарий. Любая ошибка WP - мягкий выход, контейнер живёт.
# ------------------------------------------------------------------------------
if ! wp_check_required_binaries; then
    err "required binaries missing; WordPress skipped"
    return 0 2>/dev/null || exit 0
fi

if ! wp_check_installer_bundle; then
    err "WP bundle incomplete; WordPress skipped"
    return 0 2>/dev/null || exit 0
fi

if ! wp_ensure_database; then
    err "WordPress database preparation failed"
    return 0 2>/dev/null || exit 0
fi

wp_apache_apply() {
    local out f

    # 01. Одна строка Include на весь наш конфиг.
    if ! grep -qF "IncludeOptional ${MB_APACHE_DIR}/" /etc/apache2/apache2.conf 2>/dev/null; then
        printf '\n# MikroBILL WordPress (modules/05-web.sh)\nIncludeOptional %s/*.conf\n' \
            "$MB_APACHE_DIR" >> /etc/apache2/apache2.conf
        log "IncludeOptional added to apache2.conf"
    fi

    # 02. Генерация конфига.
    wp_write_apache

    # 03. Configtest нового конфига.
    if ! out=$(apachectl configtest 2>&1); then
        err "Apache configtest failed, disabling WP snippet to keep billing web alive:"
        printf '%s\n' "$out" >&2
        for f in /etc/apache2/https.conf /etc/apache2/admin.conf; do
            [ -f "$f" ] || err "missing core config: $f (plain Include in apache2.conf)"
        done
        mv -f "$MB_APACHE_CONF" "${MB_APACHE_CONF}.bad" 2>/dev/null || true
        apachectl configtest >/dev/null 2>&1 || err "Apache config still broken after disabling WP snippet"
        return 1
    fi

    # 04. Остановка Apache (если запущен) и старт с новым конфигом.
    if apache_running; then
        apachectl stop 2>/dev/null || true
        sleep 1
    fi

    if ! out=$(apachectl start 2>&1); then
        err "Apache failed to start: $out"
        return 1
    fi

    if ! apache_running; then
        err "Apache is NOT running after start"
        return 1
    fi

    log "Apache started with new config"
    return 0
}

wp_set_urls "$WP_BASE_URL" || true

cat > "$WP_STATE" <<EOF
WP_MODE='${WP_MODE}'
WP_DOMAIN='${WP_DOMAIN}'
LK_DOMAIN='${LK_DOMAIN}'
WP_BASE_URL='${WP_BASE_URL}'
WP_CERT='${WP_CERT}'
EOF

log "WordPress ready: $WP_BASE_URL (LK: https://${LK_DOMAIN}), admin nets: ${REQ_IP:-any}"

return 0 2>/dev/null || exit 0
