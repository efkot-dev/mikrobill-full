#!/bin/bash
# ==============================================================================
# 05-web.sh
#
# Apache + ACME (file-mode) + опциональный WordPress.
#
# Режимы:
#   file   - есть /mikrobill-data/domains.conf: ACME/https.conf/cron наши;
#            ядро в GUI должно стоять в "HTTPS на внешнем хостинге".
#   legacy - файла нет: домены из SAN серта ядра; ACME/https.conf/cron ядра.
#   none   - источника доменов нет: только base-web ядра, WP не обслуживается.
#
# Принципы: source-ится; ошибки WP не роняют контейнер; оффлайн из образа;
# Apache стартует ВСЕГДА (base-web ядра), ранние выходы его не гасят.
#
# Блоки:
# 01. Килл-свитч, пути, функции.
# 02. Сеть / REQ_IP.
# 03. Env-материализация domains.conf + режим + выбор.
# 04. Apache: конфиг стадия 1 + старт (всегда).
# 05. ACME issue + install-cert + cron-guard (только file-mode).
# 06. Apache: стадия 2 (graceful), если серт появился в этом старте.
# 07. WordPress: секреты/БД/install/upgrade/menu/urls/state.
# ==============================================================================

# ------------------------------------------------------------------------------
# 01. Килл-свитч, пути, функции.
# ------------------------------------------------------------------------------
if [ "${ENABLE_WP:-1}" = "0" ]; then
    echo "[wp] ENABLE_WP=0 - WordPress disabled by kill-switch"
    return 0 2>/dev/null || exit 0
fi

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
DOMAINS_FILE="${DOMAINS_FILE:-/mikrobill-data/domains.conf}"
HTTPS_CONF="${HTTPS_CONF:-/etc/apache2/https.conf}"
ACME_HOME="${ACME_HOME:-/root/.acme.sh}"
WP_SSL_DIR="${WP_SSL_DIR:-/etc/apache2/cert}"
WP_SSL_CERT="${WP_SSL_CERT:-${WP_SSL_DIR}/mikrobill.crt}"
WP_SSL_KEY="${WP_SSL_KEY:-${WP_SSL_DIR}/mikrobill.key}"
WP_SSL_CHAIN="${WP_SSL_CHAIN:-${WP_SSL_DIR}/mikrobill.chain}"

export WP_CLI_DISABLE_AUTO_CHECK_UPDATE=1
mkdir -p "$WP_DATA" "$WP_DIR" "$SECRET_DIR" "$MB_APACHE_DIR" \
         "${WEB_DIR}/.well-known/acme-challenge"

log() { local m; m="$(date '+%Y-%m-%d %H:%M:%S') [wp] $*"; echo "$m"; echo "$m" >> "$WP_LOG" 2>/dev/null || true; }
err() { local m; m="$(date '+%Y-%m-%d %H:%M:%S') [wp][error] $*"; echo "$m" >&2; echo "$m" >> "$WP_LOG" 2>/dev/null || true; }
if ! declare -F sql_escape >/dev/null 2>&1; then sql_escape() { printf '%s' "$1" | sed "s/'/''/g"; }; fi
WPCLI() { wp --allow-root --path="$WP_DIR" "$@"; }
apache_running() { pidof apache2 >/dev/null 2>&1 || pgrep -x apache2 >/dev/null 2>&1; }
mb_listen_count() { grep -RhE "^[[:space:]]*Listen[[:space:]]+([^[:space:]]*:)?$1([[:space:]]|$)" /etc/apache2 2>/dev/null | wc -l | tr -d ' '; }
calc_service_net() {
    local cidr="$1" ip prefix o1 o2 o3 o4 ipint mask net
    ip=${cidr%/*}; prefix=${cidr#*/}
    IFS=. read -r o1 o2 o3 o4 <<<"$ip"
    ipint=$(( (o1<<24)+(o2<<16)+(o3<<8)+o4 ))
    mask=$(( (0xFFFFFFFF << (32-prefix)) & 0xFFFFFFFF ))
    net=$(( ipint & mask ))
    echo "$(( (net>>24)&255 )).$(( (net>>16)&255 )).$(( (net>>8)&255 )).$(( net&255 ))/$prefix"
}
wp_check_required_binaries() { local b m=0; for b in wp unzip openssl mysql; do command -v "$b" >/dev/null 2>&1 || { err "required binary not found: $b"; m=1; }; done; return "$m"; }
wp_check_installer_bundle() { [ -f "$WP_INSTALLERS/wordpress-ru_RU.zip" ] || { err "WordPress core archive not found"; return 1; }; }
wp_bundle_hash() { if [ -f "$WP_INSTALLERS/BUNDLE_HASH" ]; then cat "$WP_INSTALLERS/BUNDLE_HASH"; return; fi; if [ -f "$WP_INSTALLERS/manifest.json" ] && command -v jq >/dev/null 2>&1; then jq -r '.bundle_hash // "unknown"' "$WP_INSTALLERS/manifest.json"; return; fi; echo "unknown"; }

wp_resolve_cert() {
    [ -s "$WP_SSL_CERT" ] && [ -s "$WP_SSL_KEY" ] || { WP_SSL_CHAIN=""; return 1; }
    [ -s "$WP_SSL_CHAIN" ] || WP_SSL_CHAIN=""
    local c k
    c=$(openssl x509 -in "$WP_SSL_CERT" -noout -pubkey 2>/dev/null)
    k=$(openssl pkey -in "$WP_SSL_KEY" -pubout 2>/dev/null)
    [ -n "$c" ] && [ "$c" = "$k" ] || { WP_SSL_CHAIN=""; return 1; }
    return 0
}
wp_cert_has_name() {
    local name san
    name=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    san=$(openssl x509 -in "$WP_SSL_CERT" -noout -ext subjectAltName 2>/dev/null)
    [ -n "$san" ] || san=$(openssl x509 -in "$WP_SSL_CERT" -noout -text 2>/dev/null | grep -A1 'Subject Alternative Name')
    san=$(printf '%s' "$san" | tr 'A-Z' 'a-z' | tr -d ' ')
    case "$san" in *"dns:${name}"*) return 0;; esac
    case "$name" in www.*) case "$san" in *"dns:*.${name#www.}"*) return 0;; esac;; esac
    return 1
}
wp_list_san() { openssl x509 -in "$WP_SSL_CERT" -noout -ext subjectAltName 2>/dev/null | tr ',' '\n' | grep -oiP '(?<=dns:)[^,\s]+' | tr 'A-Z' 'a-z'; }
wp_cert_expired() { openssl x509 -in "$WP_SSL_CERT" -noout -checkend 0 >/dev/null 2>&1 && return 1; return 0; }

# ------------------------------------------------------------------------------
# 02. Сеть / REQ_IP.
# ------------------------------------------------------------------------------
log "container address: ${CONTAINER_IP:-unknown}/${CONTAINER_MASK:-unknown} (iface: ${MB_IFACE:-unknown})"
REQ_IP=""
[ -n "${CONTAINER_IP:-}" ] && REQ_IP=$(calc_service_net "${CONTAINER_IP}/${CONTAINER_MASK}")
if [ -n "$WP_ADMIN_NETWORKS" ]; then REQ_IP="$REQ_IP $(printf '%s' "$WP_ADMIN_NETWORKS" | tr ',' ' ' | tr -s ' ')"; fi
REQ_IP=$(printf '%s' "$REQ_IP" | sed 's/^ *//;s/ *$//')

# ------------------------------------------------------------------------------
# 03. Источник доменов + режим + выбор LK/WP/apex.
#
# 03a. Материализация domains.conf из env (env-first):
#      MB_DOMAIN + MB_LK_PREFIX (дефолт lk) -> файл с маркером автогенерации.
#      Ручной файл (без маркера) всегда приоритетнее env.
#      ENABLE_WP=0 вышел в блоке 01: домен без WP уходит установщику (06), не сюда.
# ------------------------------------------------------------------------------
MB_DOMAIN="${MB_DOMAIN:-}"
MB_LK_PREFIX="${MB_LK_PREFIX:-lk}"

mb_valid_domain() { printf '%s' "$1" | grep -Eq '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'; }
mb_valid_label()  { printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$'; }

if [ -n "$MB_DOMAIN" ]; then
    MB_DOMAIN=$(printf '%s' "$MB_DOMAIN" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
    MB_LK_PREFIX=$(printf '%s' "$MB_LK_PREFIX" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
    [ -n "$MB_LK_PREFIX" ] || MB_LK_PREFIX=lk
    if ! mb_valid_domain "$MB_DOMAIN"; then
        err "MB_DOMAIN invalid: '${MB_DOMAIN}' - domains.conf not generated"
    elif ! mb_valid_label "$MB_LK_PREFIX" || [ "$MB_LK_PREFIX" = www ]; then
        err "MB_LK_PREFIX invalid or reserved: '${MB_LK_PREFIX}' - domains.conf not generated"
    else
        _fp="# generated: domain=${MB_DOMAIN} prefix=${MB_LK_PREFIX}"
        _first=""
        [ -s "$DOMAINS_FILE" ] && _first=$(head -1 "$DOMAINS_FILE" | sed 's/^\xEF\xBB\xBF//' | tr -d '\r')
        _write=0
        if [ ! -s "$DOMAINS_FILE" ]; then
            _write=1
        elif printf '%s' "$_first" | grep -q '^# generated: '; then
            [ "$_first" = "$_fp" ] || _write=1
        else
            log "manual domains.conf found - env ignored (manual file wins)"
        fi
        if [ "$_write" = 1 ]; then
            printf '%s\n%s.%s\nwww.%s\n%s\n' \
                "$_fp" "$MB_LK_PREFIX" "$MB_DOMAIN" "$MB_DOMAIN" "$MB_DOMAIN" > "$DOMAINS_FILE"
            log "domains.conf generated from env: ${MB_LK_PREFIX}.${MB_DOMAIN} www.${MB_DOMAIN} ${MB_DOMAIN}"
        fi
    fi
fi

MODE=none; LIST=""; LK_DOMAIN=""; WP_DOMAIN=""; APEX=""; WP_CERT=0
if [ -s "$DOMAINS_FILE" ]; then
    MODE=file
    # BOM/CRLF/case/дедуп/комментарии: WinBox-правки и маркер не должны ломать ACME.
    LIST=$(sed '1s/^\xEF\xBB\xBF//' "$DOMAINS_FILE" | tr -d '\r' | tr 'A-Z' 'a-z' \
           | tr ' \t' '\n\n' | grep -v '^#' | grep -v '^$' | awk '!seen[$0]++')
elif wp_resolve_cert && [ -n "$(wp_list_san)" ]; then
    MODE=legacy
    LIST=$(wp_list_san)
fi

if [ -n "$LIST" ]; then
    LK_DOMAIN=$(printf '%s\n' "$LIST" | head -1)
    _seen=""
    while IFS= read -r _n; do
        [ -n "$_n" ] || continue
        [ "$_n" = "$LK_DOMAIN" ] && continue
        case "$_n" in
            www.*) _a="${_n#www.}"; _w="$_n";;
            \*.*)  _a="${_n#*.}";  _w="www.$_a";;
            *)     _a="$_n";       _w="www.$_n";;
        esac
        case " $_seen " in *" $_a "*) continue;; esac
        if [ -n "$WP_DOMAIN" ]; then log "SAN ignored (family selected first): $_n"; continue; fi
        _seen="$_seen $_a"
        if wp_cert_has_name "$_w" && wp_cert_has_name "$_a"; then WP_DOMAIN="$_w"; APEX="$_a"
        elif wp_cert_has_name "$_w"; then WP_DOMAIN="$_w"
        elif wp_cert_has_name "$_a"; then WP_DOMAIN="$_a"; fi
    done <<EOF
$LIST
EOF
fi
wp_resolve_cert && WP_CERT=1
[ "$WP_CERT" = 1 ] && wp_cert_expired && log "WARNING: certificate is expired - serving anyway"
log "mode=$MODE lk=${LK_DOMAIN:-none} wp=${WP_DOMAIN:-none} apex=${APEX:-none} cert=$WP_CERT"

# ------------------------------------------------------------------------------
# 04. Apache: конфиг + старт (всегда).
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
        echo "# admin network unknown: wp-admin/wp-login NOT restricted"
    fi
}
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
mb_logs_block() { cat <<EOF
    ErrorLog \${APACHE_LOG_DIR}/mb-$1-error.log
    CustomLog \${APACHE_LOG_DIR}/mb-$1-access.log combined
EOF
}

# file-mode: https.conf наш (Listen 443 + catch-all + LK). legacy: не трогаем.
wp_write_https() {
    [ "$MODE" = file ] || return 0
    if [ "$WP_CERT" != 1 ]; then
        echo "# stub: certificate not issued yet (modules/05-web.sh)" > "$HTTPS_CONF"
    else
        {
            [ "$(mb_listen_count 443)" = 0 ] && echo "Listen 443"
            cat <<EOF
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
    ServerName ${LK_DOMAIN}
$(mb_ssl_block)
    DocumentRoot ${WEB_DIR}
    <Directory ${WEB_DIR}>
        Options -Indexes +FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
$(mb_acme_block)
$(mb_logs_block lk-ssl)
</VirtualHost>
EOF
        } > "$HTTPS_CONF"
    fi
    grep -q 'https.conf' /etc/apache2/apache2.conf 2>/dev/null || \
        printf '\nIncludeOptional %s\n' "$HTTPS_CONF" >> /etc/apache2/apache2.conf
}

wp_write_apache() {
    {
        echo "# MikroBILL WordPress - generated by modules/05-web.sh, do not edit"
        echo "# mode=${MODE} wp=${WP_DOMAIN:-none} cert=${WP_CERT}"
        mb_global_block
        # WP обслуживается только при готовом серте и выбранном домене.
        if [ "$WP_CERT" = 1 ] && [ -n "$WP_DOMAIN" ]; then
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
            # legacy: catch-all живёт здесь; file-mode: он в https.conf.
            if [ "$MODE" != file ]; then
                cat <<EOF
<IfModule mod_ssl.c>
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
EOF
            else
                echo "<IfModule mod_ssl.c>"
            fi
            cat <<EOF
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
        fi
    } > "$MB_APACHE_CONF"
}

wp_apache_apply() {
    local out i
    grep -qF "IncludeOptional ${MB_APACHE_DIR}/" /etc/apache2/apache2.conf 2>/dev/null || \
        printf '\n# MikroBILL WordPress (modules/05-web.sh)\nIncludeOptional %s/*.conf\n' "$MB_APACHE_DIR" >> /etc/apache2/apache2.conf
    wp_write_https
    wp_write_apache
    if ! out=$(apachectl configtest 2>&1); then
        err "Apache configtest failed, disabling WP snippet:"
        printf '%s\n' "$out" >&2
        mv -f "$MB_APACHE_CONF" "${MB_APACHE_CONF}.bad" 2>/dev/null || true
        return 1
    fi
    for i in 1 2 3; do
        if apache_running; then out=$(apachectl graceful 2>&1) && break
        else out=$(apachectl start 2>&1) && break; fi
        err "Apache apply attempt $i failed: $out"
        sleep 2
    done
    apache_running || { err "Apache is NOT running after apply"; return 1; }
    return 0
}

wp_apache_apply || err "Apache apply had errors"

# ------------------------------------------------------------------------------
# 05. ACME issue + install-cert + cron-guard (только file-mode).
# ------------------------------------------------------------------------------
NEED_ISSUE=0
if [ "$MODE" = file ]; then
    if [ "$WP_CERT" != 1 ]; then NEED_ISSUE=1
    else
        while IFS= read -r _d; do [ -n "$_d" ] || continue; wp_cert_has_name "$_d" || NEED_ISSUE=1; done <<EOF
$LIST
EOF
    fi
    if [ "$NEED_ISSUE" = 1 ]; then
        if [ -x "$ACME_HOME/acme.sh" ]; then
            _args=""
            while IFS= read -r _d; do [ -n "$_d" ] && _args="$_args -d $_d"; done <<EOF
$LIST
EOF
            # shellcheck disable=SC2086
            "$ACME_HOME/acme.sh" --issue --home "$ACME_HOME" --webroot "$WEB_DIR" $_args \
                || err "acme issue failed (offline/DNS?) - will retry next start"
            "$ACME_HOME/acme.sh" --install-cert --home "$ACME_HOME" -d "$LK_DOMAIN" \
                --cert-file "$WP_SSL_CERT" --key-file "$WP_SSL_KEY" --ca-file "$WP_SSL_CHAIN" \
                --reloadcmd "apachectl graceful" || err "acme install-cert failed"
            wp_resolve_cert && WP_CERT=1
        else
            err "acme.sh not found at $ACME_HOME - issue skipped"
        fi
    fi
    pidof cron >/dev/null 2>&1 || cron
    crontab -l 2>/dev/null | grep -q 'acme.sh --cron' || \
        "$ACME_HOME/acme.sh" --install-cronjob --home "$ACME_HOME" >/dev/null 2>&1 || true
fi

# ------------------------------------------------------------------------------
# 06. Apache стадия 2: серт появился в этом старте -> перегенерация + graceful.
# ------------------------------------------------------------------------------
if [ "$MODE" = file ] && [ "$NEED_ISSUE" = 1 ]; then
    wp_apache_apply || err "Apache stage2 apply had errors"
fi

# ------------------------------------------------------------------------------
# 07. WordPress.
# ------------------------------------------------------------------------------
wp_ensure_database() {
    local re='^[A-Za-z0-9_]+$' n u p
    [[ "$WP_DB_NAME" =~ $re && "$WP_DB_USER" =~ $re ]] || { err "bad WP_DB_NAME/WP_DB_USER"; return 1; }
    n=$(sql_escape "$WP_DB_NAME"); u=$(sql_escape "$WP_DB_USER"); p=$(sql_escape "$WP_DB_PASS")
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
}
# WP install/upgrade functions - restored from 05-web.sh @ e2463e4 (block 09)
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

# Меню со ссылкой на ЛК. Идемпотентно.
wp_create_menu() {
    local mid lk_url
    [ -n "${LK_DOMAIN:-}" ] || return 0
    WPCLI core is-installed >/dev/null 2>&1 || return 0          # FIX: guard
    lk_url="https://${LK_DOMAIN}"

    mid=$(WPCLI term list nav_menu --name=Main --field=term_id 2>/dev/null | head -1)   # FIX: было menu list --name (несуществующий параметр)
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

if [ "$WP_CERT" = 1 ] && [ -n "$WP_DOMAIN" ]; then
    WP_BASE_URL="https://${WP_DOMAIN}"
    WP_ADMIN_EMAIL="${WP_ADMIN_EMAIL:-admin@${WP_DOMAIN#www.}}"
    if wp_check_required_binaries && wp_check_installer_bundle; then
        if [ -n "${WP_DB_PASS:-}" ]; then printf '%s' "$WP_DB_PASS" > "$SECRET_DIR/wp_db_password"; fi
        [ -s "$SECRET_DIR/wp_db_password" ] || openssl rand -hex 16 > "$SECRET_DIR/wp_db_password"
        WP_DB_PASS=$(cat "$SECRET_DIR/wp_db_password"); chmod 600 "$SECRET_DIR/wp_db_password"
        if [ -n "${WP_ADMIN_PASS:-}" ]; then printf '%s' "$WP_ADMIN_PASS" > "$SECRET_DIR/wp_admin_password"; fi
        [ -s "$SECRET_DIR/wp_admin_password" ] || openssl rand -hex 12 > "$SECRET_DIR/wp_admin_password"
        WP_ADMIN_PASS=$(cat "$SECRET_DIR/wp_admin_password"); chmod 600 "$SECRET_DIR/wp_admin_password"
        if wp_ensure_database; then
            BUNDLE_HASH=$(wp_bundle_hash)
            if [ -f "$WP_DIR/wp-config.php" ] && WPCLI core is-installed >/dev/null 2>&1; then
                INSTALLED_HASH=$(cat "$WP_DATA/.wp_bundle_hash" 2>/dev/null || echo unknown)
                if [ "$BUNDLE_HASH" != unknown ] && [ "$INSTALLED_HASH" != "$BUNDLE_HASH" ]; then
                    wp_upgrade && printf '%s' "$BUNDLE_HASH" > "$WP_DATA/.wp_bundle_hash"
                else
                    wp_perms || true
                fi
            else
                wp_first_install && printf '%s' "$BUNDLE_HASH" > "$WP_DATA/.wp_bundle_hash"
            fi
            wp_create_menu || err "LK menu link was not created"
            wp_set_urls "$WP_BASE_URL" || true
            cat > "$WP_STATE" <<EOF
WP_MODE='${MODE}'
WP_DOMAIN='${WP_DOMAIN}'
LK_DOMAIN='${LK_DOMAIN}'
WP_BASE_URL='${WP_BASE_URL}'
WP_CERT='${WP_CERT}'
EOF
            log "WordPress ready: $WP_BASE_URL (LK: https://${LK_DOMAIN}), admin nets: ${REQ_IP:-any}"
        fi
    fi
else
    log "WordPress not served (mode=$MODE cert=$WP_CERT wp=${WP_DOMAIN:-none})"
fi

return 0 2>/dev/null || exit 0
