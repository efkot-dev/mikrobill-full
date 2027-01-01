#!/bin/bash
# ==============================================================================
# 05-web.sh
#
# Apache + ACME (env-mode) + опциональный WordPress.
#
# Режимы:
#   env  - задан MB_DOMAIN: ACME/cron наши, vhosts в mb-wp.conf; LK=P.X, WP=X (apex), www→редирект;
#          ядро в GUI должно стоять в "HTTPS на внешнем хостинге".
#   none - MB_DOMAIN не задан: только base-web ядра, WP не обслуживается.
# Домены только из env (MB_DOMAIN/MB_LK_PREFIX). domains.conf и чтение SAN серта убраны.
#
# Принципы: source-ится; ошибки WP не роняют контейнер; оффлайн из образа;
# Apache стартует ВСЕГДА (base-web ядра), ранние выходы его не гасят; MB_WEB=0 — headless, веб выключен полностью.
#
# Блоки:
# 00. Web = off
# 01. Килл-свитч, пути, функции.
# 02. Сеть / REQ_IP.
# 03. Домены из env + выбор LK/WP/apex.
# 04. Apache: конфиг стадия 1 + старт (всегда).
# 05. ACME issue + install-cert + cron-guard (только env-mode).
# 06. Apache: стадия 2 (graceful), если серт появился в этом старте.
# 07. WordPress: секреты/БД/install/upgrade/menu/urls/state.
# ==============================================================================

# MB_WEB=0: headless — веб-часть выключена полностью (Apache/PHP/cron не нужны).
if [ "${MB_WEB:-1}" = "0" ]; then
    echo "[web] MB_WEB=0 - headless mode, web stack disabled"
    return 0 2>/dev/null || exit 0
fi

# Low-RAM: ужимаем prefork и PHP до старта Apache (ядро поднимет его через shim).
if [ "${MB_LOW_RAM:-0}" = "1" ]; then
    echo "[web] low-RAM profile: prefork 5 workers, php memory_limit 128M"
    sed -i -E \
        -e 's/^[[:space:]]*StartServers[[:space:]].*/    StartServers 1/' \
        -e 's/^[[:space:]]*MinSpareServers[[:space:]].*/    MinSpareServers 1/' \
        -e 's/^[[:space:]]*MaxSpareServers[[:space:]].*/    MaxSpareServers 2/' \
        -e 's/^[[:space:]]*MaxRequestWorkers[[:space:]].*/    MaxRequestWorkers 5/' \
        /etc/apache2/mods-available/mpm_prefork.conf
    for _mb_ini in /etc/php/8.4/apache2/php.ini /etc/php/8.4/cli/php.ini; do
        [ -f "$_mb_ini" ] && sed -i 's/^memory_limit = .*/memory_limit = 128M/' "$_mb_ini"
    done
fi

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
# 443 принадлежит обвязке. Гасим Listen 443 в ports.conf идемпотентно:
# ядро/тесты могут комментировать ports.conf сами, и тогда без нашего
# Listen в mb-wp.conf порт 443 не слушается вообще. Дубль Listen тоже
# недопустим (apache не стартует), поэтому владелец ровно один — mb-wp.conf.
mb_own_listen_443() {
    [ -f /etc/apache2/ports.conf ] || return 0
    sed -i -E 's/^([[:space:]]*)(Listen[[:space:]]+([^[:space:]]*:)?443([[:space:]].*)?)$/\1# \2 # owned by mb-wp.conf/' /etc/apache2/ports.conf
}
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

wp_cert_expired() { openssl x509 -in "$WP_SSL_CERT" -noout -checkend 0 >/dev/null 2>&1 && return 1; return 0; }

# ------------------------------------------------------------------------------
# 02. Сеть / REQ_IP.
# ------------------------------------------------------------------------------
log "container address: ${CONTAINER_IP:-unknown}/${CONTAINER_MASK:-unknown} (iface: ${MB_IFACE:-unknown})"
REQ_IP=""
# Host-network (VPS): «служебная сеть» = сеть самого хоста, авто-Require ip
# отрезал бы удалённого админа. Ограничиваем только явными WP_ADMIN_NETWORKS.
if [ "${MB_HOST_NETWORK:-0}" != "1" ]; then
    [ -n "${CONTAINER_IP:-}" ] && REQ_IP=$(calc_service_net "${CONTAINER_IP}/${CONTAINER_MASK}")
fi
if [ -n "$WP_ADMIN_NETWORKS" ]; then REQ_IP="$REQ_IP $(printf '%s' "$WP_ADMIN_NETWORKS" | tr ',' ' ' | tr -s ' ')"; fi
REQ_IP=$(printf '%s' "$REQ_IP" | sed 's/^ *//;s/ *$//')

# ------------------------------------------------------------------------------
# 03. Домены из env (единственный источник) + выбор LK/WP/www-alias..
# MB_DOMAIN + MB_LK_PREFIX (дефолт lk) -> LK=P.X, WP=X (apex), www.X→редирект на apex.
# Смена домена на живой установке = правка env контейнера + рестарт.
# ENABLE_WP=0 вышел в блоке 01 (домен без WP уходит установщику 06).
# ------------------------------------------------------------------------------
MB_DOMAIN=$(printf '%s' "${MB_DOMAIN:-}" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
MB_LK_PREFIX=$(printf '%s' "${MB_LK_PREFIX:-lk}" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')
[ -n "$MB_LK_PREFIX" ] || MB_LK_PREFIX=lk

mb_valid_domain() { printf '%s' "$1" | grep -Eq '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'; }
mb_valid_label()  { printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$'; }

MODE=none; LIST=""; LK_DOMAIN=""; WP_DOMAIN=""; WP_ALIAS=""; WP_CERT=0
if [ -n "$MB_DOMAIN" ]; then
    if ! mb_valid_domain "$MB_DOMAIN"; then
        err "MB_DOMAIN invalid: '${MB_DOMAIN}' - WordPress not served"
    elif ! mb_valid_label "$MB_LK_PREFIX" || [ "$MB_LK_PREFIX" = www ]; then
        err "MB_LK_PREFIX invalid or reserved: '${MB_LK_PREFIX}' - WordPress not served"
    else
        MODE=env
        LK_DOMAIN="${MB_LK_PREFIX}.${MB_DOMAIN}"
        WP_DOMAIN="${MB_DOMAIN}"
        WP_ALIAS="www.${MB_DOMAIN}"
        LIST="${LK_DOMAIN}
${WP_DOMAIN}
${WP_ALIAS}"
    fi
fi
wp_resolve_cert && WP_CERT=1
[ "$WP_CERT" = 1 ] && wp_cert_expired && log "WARNING: certificate is expired - serving anyway"
log "mode=$MODE lk=${LK_DOMAIN:-none} wp=${WP_DOMAIN:-none} alias=${WP_ALIAS:-none} cert=$WP_CERT"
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

wp_write_apache() {
    {
        echo "# MikroBILL WordPress - generated by modules/05-web.sh, do not edit"
        echo "# mode=${MODE} wp=${WP_DOMAIN:-none} cert=${WP_CERT}"
        mb_global_block
        if [ "$WP_CERT" = 1 ] && [ -n "$WP_DOMAIN" ]; then
            [ "$(mb_listen_count 443)" = 0 ] && echo "Listen 443"
            cat <<EOF
<VirtualHost *:80>
    ServerName ${LK_DOMAIN}
$(mb_acme_block)
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^/(.*)\$ https://${LK_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block lk-http)
</VirtualHost>
<VirtualHost *:80>
    ServerName ${WP_DOMAIN}
$(mb_acme_block)
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block wp-http)
</VirtualHost>
EOF
            if [ -n "$WP_ALIAS" ]; then
                cat <<EOF
<VirtualHost *:80>
    ServerName ${WP_ALIAS}
$(mb_acme_block)
    RewriteEngine On
    RewriteCond %{REQUEST_URI} !^/\.well-known/acme-challenge/
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block wp-www)
</VirtualHost>
EOF
            fi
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
<VirtualHost 0.0.0.0:443>
    ServerName ${WP_DOMAIN}
$(mb_ssl_block)
$(mb_acme_block)
$(mb_docroot_block)
$(mb_logs_block wp-ssl)
</VirtualHost>
EOF
            if [ -n "$WP_ALIAS" ]; then
                cat <<EOF
<VirtualHost 0.0.0.0:443>
    ServerName ${WP_ALIAS}
$(mb_ssl_block)
    RewriteEngine On
    RewriteRule ^/(.*)\$ https://${WP_DOMAIN}/\$1 [R=301,L]
$(mb_logs_block wp-www-ssl)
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
    mb_own_listen_443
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
# 05. ACME issue + install-cert + cron-guard (только env-mode).
# ------------------------------------------------------------------------------
NEED_ISSUE=0
if [ "$MODE" = env ]; then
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
            if "$ACME_HOME/acme.sh" --issue --server letsencrypt --keylength 2048 \
                   --home "$ACME_HOME" --webroot "$WEB_DIR" $_args; then
                "$ACME_HOME/acme.sh" --install-cert --home "$ACME_HOME" -d "$LK_DOMAIN" \
                    --cert-file "$WP_SSL_CERT" --key-file "$WP_SSL_KEY" --ca-file "$WP_SSL_CHAIN" \
                    --reloadcmd "apachectl graceful" || err "acme install-cert failed"
                wp_resolve_cert && WP_CERT=1
            else
                err "acme issue failed (offline/DNS?) - will retry next start"
            fi
        else
            err "acme.sh not found at $ACME_HOME - issue skipped"
        fi
    fi
    if [ "${MB_NATIVE:-0}" = "1" ]; then systemctl enable --now cron >/dev/null 2>&1 || true; else pidof cron >/dev/null 2>&1 || cron; fi
    crontab -l 2>/dev/null | grep -q 'acme.sh --cron' || \
        "$ACME_HOME/acme.sh" --install-cronjob --home "$ACME_HOME" >/dev/null 2>&1 || true
fi

# ------------------------------------------------------------------------------
# 06. Apache стадия 2: серт появился в этом старте -> перегенерация + graceful.
# ------------------------------------------------------------------------------
if [ "$MODE" = env ] && [ "$NEED_ISSUE" = 1 ]; then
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

build_extra_php() {
    local k
    printf "define('FS_METHOD','direct');\n"
    printf "define('DISALLOW_FILE_EDIT',true);\n"
    printf "define('WP_AUTO_UPDATE_CORE',true);\n"
    printf "define('WP_DEBUG',false);\n"
    printf "define('WP_DEBUG_DISPLAY',false);\n"
    printf "define('WP_DEBUG_LOG',true);\n"
    printf "define('WP_ENVIRONMENT_TYPE','production');\n"
    printf "define('DISABLE_WP_CRON',true);\n"
    printf "define('WP_CACHE',true);\n"
    printf "define('WP_MEMORY_LIMIT','256M');\n"
    printf "define('WP_MAX_MEMORY_LIMIT','256M');\n"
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

wp_create_menu() {
    local mid lk_url items_json pos slug pid title id dup
    [ -n "${LK_DOMAIN:-}" ] || return 0
    WPCLI core is-installed >/dev/null 2>&1 || return 0
    lk_url="https://${LK_DOMAIN}"

    mid=$(WPCLI term list nav_menu --name=Main --field=term_id 2>/dev/null | head -1)
    if [ -z "$mid" ]; then
        mid=$(WPCLI menu create Main --porcelain 2>/dev/null)
        if [ -z "$mid" ]; then
            err "cannot create menu 'Main'"
            return 1
        fi
    fi

    # Единый блок меню: страницы сайта (те же slug, что в wp_create_pages) + ЛК последним.
    # Идемпотентно: наш пункт оставляем первый, дубли от прошлых прогонов удаляем,
    # отсутствующие добавляем, порядок фиксируем позициями. Повторный прогон не ломает.
    # Поля menu item list: db_id,type,title,link,position,object,object_id (поля url НЕТ).
    items_json=$(WPCLI menu item list "$mid" --format=json \
        --fields=db_id,type,title,link,position,object,object_id 2>/dev/null)
    [ -n "$items_json" ] || items_json="[]"

    pos=0
    for slug in home tariffs contacts privacy; do
        pid=$(WPCLI post list --post_type=page --name="$slug" --field=ID 2>/dev/null | head -1)
        [ -n "$pid" ] || continue
        title=$(WPCLI post get "$pid" --field=post_title 2>/dev/null)
        [ -n "$title" ] || title="$slug"
        pos=$((pos+1))
        id=$(printf '%s' "$items_json" | jq -r --arg p "$pid" \
            '[.[] | select(.type=="post_type" and .object=="page" and (.object_id|tostring)==$p) | .db_id] | .[0] // empty' 2>/dev/null)
        for dup in $(printf '%s' "$items_json" | jq -r --arg p "$pid" \
            '[.[] | select(.type=="post_type" and .object=="page" and (.object_id|tostring)==$p) | .db_id] | .[1:][]' 2>/dev/null); do
            WPCLI menu item delete "$dup" >/dev/null 2>&1 || true
        done
        if [ -z "$id" ]; then
            id=$(WPCLI menu item add-post "$mid" "$pid" --title="$title" --porcelain 2>/dev/null)
        fi
        [ -n "$id" ] && WPCLI menu item update "$id" --position="$pos" >/dev/null 2>&1 || true
    done

    pos=$((pos+1))
    id=$(printf '%s' "$items_json" | jq -r --arg u "${lk_url%/}" --arg t "Личный кабинет" \
        '[.[] | select(.type=="custom" and (((.link//"")|rtrimstr("/"))==$u or .title==$t)) | .db_id] | .[0] // empty' 2>/dev/null)
    for dup in $(printf '%s' "$items_json" | jq -r --arg u "${lk_url%/}" --arg t "Личный кабинет" \
        '[.[] | select(.type=="custom" and (((.link//"")|rtrimstr("/"))==$u or .title==$t)) | .db_id] | .[1:][]' 2>/dev/null); do
        WPCLI menu item delete "$dup" >/dev/null 2>&1 || true
    done
    if [ -z "$id" ]; then
        id=$(WPCLI menu item add-custom "$mid" "Личный кабинет" "$lk_url" --porcelain 2>/dev/null)
    fi
    [ -n "$id" ] && WPCLI menu item update "$id" --position="$pos" >/dev/null 2>&1 || true

    WPCLI menu location assign "$mid" primary >/dev/null 2>&1 \
        || log "theme has no 'primary' menu location - menu left unassigned"
    log "menu synced: pages + LK, positions 1..${pos}"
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

# Доводка wp-config на ЖИВОЙ установке: константы из build_extra_php попадают
# только в first install, поэтому здесь добавляем недостающее (set-if-missing)
# и форсим политику обвязки. Уже определённые вручную служебные не перетираем.
wp_tune_config() {
    local name val cur
    WPCLI core is-installed >/dev/null 2>&1 || return 0
    while read -r name val; do
        [ -n "$name" ] || continue
        WPCLI config has "$name" >/dev/null 2>&1 && continue
        if WPCLI config set "$name" "$val" --raw >/dev/null 2>&1; then
            log "wp-config: + $name"
        else
            err "wp-config: cannot set $name"
        fi
    done <<'EOF'
DISABLE_WP_CRON true
WP_DEBUG_DISPLAY false
WP_DEBUG_LOG true
WP_ENVIRONMENT_TYPE 'production'
EOF
    # Политика обвязки (форсим и на живой установке): мажорные автоапдейты ядра,
    # потолок памяти 256M. AUTOMATIC_UPDATER_DISABLED глушил бы вообще всё — убираем.
    cur=$(WPCLI config get WP_AUTO_UPDATE_CORE 2>/dev/null)
    if [ "$cur" != "true" ]; then
        WPCLI config set WP_AUTO_UPDATE_CORE true --raw >/dev/null 2>&1 \
            && log "wp-config: WP_AUTO_UPDATE_CORE -> true (major+minor auto)" \
            || err "wp-config: cannot set WP_AUTO_UPDATE_CORE"
    fi
    if WPCLI config has AUTOMATIC_UPDATER_DISABLED >/dev/null 2>&1; then
        WPCLI config delete AUTOMATIC_UPDATER_DISABLED >/dev/null 2>&1 \
            && log "wp-config: - AUTOMATIC_UPDATER_DISABLED" \
            || err "wp-config: cannot delete AUTOMATIC_UPDATER_DISABLED"
    fi
    cur=$(WPCLI config get WP_MAX_MEMORY_LIMIT 2>/dev/null)
    if [ "$cur" != "256M" ]; then
        WPCLI config set WP_MAX_MEMORY_LIMIT "'256M'" --raw >/dev/null 2>&1 \
            && log "wp-config: WP_MAX_MEMORY_LIMIT -> 256M" \
            || err "wp-config: cannot set WP_MAX_MEMORY_LIMIT"
    fi
    return 0
}

# Системный cron вместо wp-cron на хитах: расписание UpdraftPlus, автоапдейты
# ядра и чистка кэша должны срабатывать и на малопосещаемом сайте. Crontab живёт
# в rootfs образа и пересоздаётся при repull — guard идемпотентный, как у ACME.
wp_cron_guard() {
    WPCLI core is-installed >/dev/null 2>&1 || return 0
    if [ "${MB_NATIVE:-0}" = "1" ]; then systemctl enable --now cron >/dev/null 2>&1 || true; else pidof cron >/dev/null 2>&1 || cron; fi
    crontab -l 2>/dev/null | grep -q 'wp cron event run' && return 0
    if (crontab -l 2>/dev/null; printf '%s\n' \
        "*/15 * * * * /usr/local/bin/wp --allow-root --path=${WP_DIR} cron event run --due-now >/dev/null 2>&1") | crontab -; then
        log "system cron for wp-cron installed (*/15)"
    else
        err "cannot install wp-cron crontab"
    fi
    return 0
}

# Разовая чистка сайта (маркер персистентный, в /mikrobill-data): закрываем
# комментарии, убираем Hello/Akismet из core-zip и лишние дефолтные темы
# (одну оставляем как fallback). Повторные рестарты/repull не повторяют.
wp_migrate_v1() {
    local marker="${WP_DATA}/.wp_tune_v1" p t keep
    [ -f "$marker" ] && return 0
    WPCLI core is-installed >/dev/null 2>&1 || return 0
    WPCLI option update default_comment_status closed >/dev/null 2>&1 || true
    WPCLI option update default_ping_status closed >/dev/null 2>&1 || true
    for p in hello akismet; do
        WPCLI plugin is-installed "$p" >/dev/null 2>&1 \
            && WPCLI plugin delete "$p" >/dev/null 2>&1 || true
    done
    keep=""
    for t in twentytwentyfive twentytwentyfour twentytwentythree; do
        WPCLI theme is-installed "$t" >/dev/null 2>&1 || continue
        if [ -z "$keep" ]; then keep="$t"; else WPCLI theme delete "$t" >/dev/null 2>&1 || true; fi
    done
    : > "$marker"
    log "one-time tune v1 applied (comments closed, hello/akismet removed, extra default themes removed)"
    return 0
}

# Page-cache (Cache Enabler): идемпотентно ставим/включаем, в т.ч. на живой
# установке после repull. WP_CACHE задаём сами ДО активации (плагин ставит его
# не всегда), drop-in advanced-cache.php берём из активации или из плагина.
wp_page_cache() {
    local fresh=0
    WPCLI core is-installed >/dev/null 2>&1 || return 0
    if ! WPCLI plugin is-installed cache-enabler >/dev/null 2>&1; then
        WPCLI plugin install cache-enabler --activate >/dev/null 2>&1 \
            || { err "page cache: cache-enabler install failed"; return 0; }
        fresh=1
        log "page cache: cache-enabler installed"
    fi
    if ! WPCLI plugin is-active cache-enabler >/dev/null 2>&1; then
        WPCLI plugin activate cache-enabler >/dev/null 2>&1 || true
        fresh=1
    fi
    if [ "$(WPCLI config get WP_CACHE 2>/dev/null)" != "true" ]; then
        WPCLI config set WP_CACHE true --raw >/dev/null 2>&1 \
            && log "wp-config: WP_CACHE -> true" || err "wp-config: cannot set WP_CACHE"
    fi
    if [ ! -f "$WP_DIR/wp-content/advanced-cache.php" ] \
       && [ -f "$WP_DIR/wp-content/plugins/cache-enabler/advanced-cache.php" ]; then
        cp -f "$WP_DIR/wp-content/plugins/cache-enabler/advanced-cache.php" \
              "$WP_DIR/wp-content/advanced-cache.php" 2>/dev/null || true
    fi
    # TTL 12ч < 24ч жизни nonce -> формы Fluent Forms не ломаются на кэше.
    # cache_expires — флаг (0/1), cache_expiry_time — часы (опция cache_enabler).
    WPCLI option patch update cache_enabler cache_expires 1 >/dev/null 2>&1 || true
    WPCLI option patch update cache_enabler cache_expiry_time 12 >/dev/null 2>&1 || true
    [ "$fresh" = 1 ] && WPCLI cache-enabler clear >/dev/null 2>&1 || true
    return 0
}


wp_install_from_network() {
    wait_for_network "https://api.wordpress.org/core/version-check/1.7/?locale=ru_RU" || return 1

    log "Downloading latest WordPress components from network..."
    wp_fetch() { curl -fSL --retry 3 --retry-delay 5 --retry-all-errors --max-time 300 "$@"; }

    CORE_JSON=$(curl -fsSL --retry 3 --retry-delay 5 --retry-all-errors \
        'https://api.wordpress.org/core/version-check/1.7/?locale=ru_RU')
    CORE_URL=$(jq -r '[.offers[] | select(.locale=="ru_RU")][0].download // empty' <<<"$CORE_JSON")
    [ -n "$CORE_URL" ] || { err "Cannot get WordPress download URL"; return 1; }

    wp_fetch "$CORE_URL" -o /tmp/wordpress.zip || { err "Cannot download WordPress"; return 1; }
    wp_fetch "https://downloads.wordpress.org/theme/kadence.zip" -o /tmp/kadence.zip || { err "Cannot download kadence"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/kadence-blocks.zip" -o /tmp/kadence-blocks.zip || { err "Cannot download kadence-blocks"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/fluentform.zip" -o /tmp/fluentform.zip || { err "Cannot download fluentform"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/fluent-smtp.zip" -o /tmp/fluent-smtp.zip || { err "Cannot download fluent-smtp"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/limit-login-attempts-reloaded.zip" -o /tmp/limit-login-attempts-reloaded.zip || { err "Cannot download limit-login-attempts-reloaded"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/updraftplus.zip" -o /tmp/updraftplus.zip || { err "Cannot download updraftplus"; return 1; }
    wp_fetch "https://downloads.wordpress.org/plugin/cache-enabler.zip" -o /tmp/cache-enabler.zip || { err "Cannot download cache-enabler"; return 1; }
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

    wp_install_from_network || { err "Cannot download WordPress components"; return 1; }

    log "first run: installing WordPress (base=$WP_BASE_URL)"

    rm -rf /tmp/wp-core; mkdir -p /tmp/wp-core
    unzip -qo /tmp/wordpress.zip -d /tmp/wp-core || { err "core unzip failed"; return 1; }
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

    WPCLI theme install /tmp/kadence.zip --activate --force || { err "theme install failed"; return 1; }
    for p in kadence-blocks fluentform fluent-smtp limit-login-attempts-reloaded updraftplus cache-enabler; do
        WPCLI plugin install "/tmp/$p.zip" --activate --force || { err "plugin install failed: $p"; return 1; }
    done

    rm -f /tmp/*.zip

    wp_create_pages
    WPCLI rewrite structure '/%postname%/' >/dev/null
    wp_write_htaccess
    wp_disable_autoupdates
    wp_perms

    log "WordPress installed. Admin: $WP_ADMIN_USER, e-mail: $WP_ADMIN_EMAIL"
    log "passwords: $SECRET_DIR/wp_admin_password, $SECRET_DIR/wp_db_password"
    return 0
}

if [ "$WP_CERT" = 1 ] && [ -n "$WP_DOMAIN" ]; then
    WP_BASE_URL="https://${WP_DOMAIN}"
    WP_ADMIN_EMAIL="${WP_ADMIN_EMAIL:-admin@${WP_DOMAIN#www.}}"
    if wp_check_required_binaries; then
        if [ -n "${WP_DB_PASS:-}" ]; then printf '%s' "$WP_DB_PASS" > "$SECRET_DIR/wp_db_password"; fi
        [ -s "$SECRET_DIR/wp_db_password" ] || openssl rand -hex 16 > "$SECRET_DIR/wp_db_password"
        WP_DB_PASS=$(cat "$SECRET_DIR/wp_db_password"); chmod 600 "$SECRET_DIR/wp_db_password"
        if [ -n "${WP_ADMIN_PASS:-}" ]; then printf '%s' "$WP_ADMIN_PASS" > "$SECRET_DIR/wp_admin_password"; fi
        [ -s "$SECRET_DIR/wp_admin_password" ] || openssl rand -hex 12 > "$SECRET_DIR/wp_admin_password"
        WP_ADMIN_PASS=$(cat "$SECRET_DIR/wp_admin_password"); chmod 600 "$SECRET_DIR/wp_admin_password"
        if wp_ensure_database; then
            if [ -f "$WP_DIR/wp-config.php" ] && WPCLI core is-installed >/dev/null 2>&1; then
                wp_tune_config || true
            else
                wp_first_install
            fi
            wp_page_cache || true
            wp_cron_guard || true
            wp_migrate_v1 || true
            wp_perms || true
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
