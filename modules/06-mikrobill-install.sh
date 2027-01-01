#!/bin/bash

# ==============================================================================
# 06-mikrobill-install.sh
#
# Обнаружение установленной версии, подготовка установщика и silent install.
#
# Блоки:
# 01. Определение установленного канала.
# 02. Проверка, нужна ли установка или восстановление.
# 02b. Локальный zip-инсталлятор на mount: наличие = флаг (пере)установки.
# 03. Подготовка установщика: валидный local zip или stable/beta с сети.
# 04. Предварительное создание web-каталогов.
# 05. Silent install; zip потребляется (удаляется) после успеха.
# 06. Копирование web-файлов и прав.
# 07. Финальная проверка ядра.
# ==============================================================================

# ------------------------------------------------------------------------------
# 01. Определение установленного канала.
# ------------------------------------------------------------------------------
INSTALLED_CHANNEL=$(cat /var/MikroBILL/mb_channel 2>/dev/null || echo "unknown")

# ------------------------------------------------------------------------------
# 02. Проверка, нужна ли установка или восстановление.
#
# Linux-версия MikroBILL использует /var/MikroBILL/MikroBILL.xml,
# поэтому проверяем именно этот путь.
# ------------------------------------------------------------------------------
NEED_INSTALL=0

if [ ! -f /var/MikroBILL/bin/MikroBILL.dll ]; then
    echo "MikroBILL.dll is missing in /var/MikroBILL/bin"
    NEED_INSTALL=1
fi

if [ ! -f /var/MikroBILL/MikroBILL.xml ]; then
    echo "MikroBILL.xml is missing in /var/MikroBILL"
    NEED_INSTALL=1
fi

# ------------------------------------------------------------------------------
# 02b. Локальный zip-инсталлятор: MikroBILL*.zip в корне mount (WinBox ->
#      <disk>/mikrobill/). Наличие валидного zip = флаг (пере)установки поверх
#      живой БД; инсталлятор MikroBILL сам корректно переустанавливает своё.
#      Валидация ДО распаковки: Installer/MikroBILL_Installer.exe +
#      Installer/MikroBILL-Install.sh + MikroBILL.dll в корне (иначе это не
#      наш инсталлятор и rm -rf INSTALL_DIR был бы опасен).
#      Несколько zip -> самый свежий по mtime. Zip удаляется после успеха.
# ------------------------------------------------------------------------------
LOCAL_ZIP=""
while IFS= read -r _mb_z; do
    [ -n "$_mb_z" ] || continue
    _mb_list=$(unzip -Z1 "$_mb_z" 2>/dev/null | tr 'A-Z' 'a-z' || true)
    if printf '%s\n' "$_mb_list" | grep -qx 'installer/mikrobill_installer.exe' \
       && printf '%s\n' "$_mb_list" | grep -qx 'installer/mikrobill-install.sh' \
       && printf '%s\n' "$_mb_list" | grep -qx 'mikrobill.dll'; then
        LOCAL_ZIP="$_mb_z"
        break
    fi
    echo "WARN: skipping $_mb_z - not a MikroBILL installer archive"
done <<EOF
$(find /mikrobill-data -maxdepth 1 -type f -iname 'mikrobill*.zip' -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)
EOF
if [ -n "$LOCAL_ZIP" ]; then
    echo "Local installer zip: $LOCAL_ZIP - presence acts as (re)install trigger"
    NEED_INSTALL=1
fi

# ------------------------------------------------------------------------------
# 03. Подготовка установщика.
# ------------------------------------------------------------------------------
if [ "$NEED_INSTALL" = "1" ]; then
    mkdir -p "$INSTALL_DIR"
    rm -rf "$INSTALL_DIR"/*

    if [ -n "$LOCAL_ZIP" ]; then
        echo "Install/repair from LOCAL installer zip: $LOCAL_ZIP (network not required)"
        MB_CHANNEL_NEXT="zip"
        if ! unzip -o "$LOCAL_ZIP" -d "$INSTALL_DIR"; then
            echo "FATAL: cannot unzip $LOCAL_ZIP (corrupt archive?)"
            exit 1
        fi
    else
        echo "Install/repair required. Selected MikroBILL version: $MB_VERSION"
        wait_for_network "https://mikro-bill.com" || { echo "FATAL: Cannot reach mikro-bill.com"; exit 1; }
        echo "Downloading MikroBILL ($MB_VERSION) from network..."
        MB_CHANNEL_NEXT="$MB_VERSION"
        if curl -fkSL --retry 3 --retry-delay 5 --retry-all-errors --max-time 600 \
            -o /tmp/mikrobill.zip "https://mikro-bill.com/downloads/$MB_VERSION"; then
            unzip -o /tmp/mikrobill.zip -d "$INSTALL_DIR"
            rm -f /tmp/mikrobill.zip
        else
            echo "FATAL: Cannot download MikroBILL installer"
            exit 1
        fi
    fi
else
    echo "MikroBILL already installed (channel: $INSTALLED_CHANNEL)"

    if [ "$INSTALLED_CHANNEL" != "unknown" ] && [ "$INSTALLED_CHANNEL" != "zip" ] && [ "$INSTALLED_CHANNEL" != "$MB_VERSION" ]; then
        echo "NOTE: MB_VERSION=$MB_VERSION differs from installed channel; channel applies only to a fresh install"
    fi
fi

# ------------------------------------------------------------------------------
# 04. Предварительное создание web-каталогов.
#
# MikroBILL/installer может пытаться делать chmod на эти каталоги.
# Если их нет, в логе появляются ошибки вида:
# chmod: cannot access '/var/www/html/payin': No such file or directory
# ------------------------------------------------------------------------------
mkdir -p "$WEB_DIR"/payin "$WEB_DIR"/actionin "$WEB_DIR"/news "$WEB_DIR"/tvin
chmod -R a=rwx "$WEB_DIR"/payin "$WEB_DIR"/actionin "$WEB_DIR"/news "$WEB_DIR"/tvin 2>/dev/null || true

# ------------------------------------------------------------------------------
# 05. Silent install.
# ------------------------------------------------------------------------------
if [ "$NEED_INSTALL" = "1" ]; then
    if [ ! -f "$INSTALL_DIR/MikroBILL.dll" ]; then
        echo "FATAL: installer MikroBILL.dll not found"
        exit 1
    fi

    echo "First run or repair: installing MikroBILL ($MB_VERSION)..."

    WEB_URL="${WEB_URL:-http://${MB_DOMAIN:-${CONTAINER_IP:-127.0.0.1}}}"

    echo "Container IP: $CONTAINER_IP"
    echo "Web URL: $WEB_URL"

    INSTALL_JSON=$(jq -c -n \
        --arg web_path "$WEB_DIR" \
        --arg web_url "$WEB_URL" \
        --arg db_ip "127.0.0.1" \
        --arg db_port "3306" \
        --arg db_name "$DB_NAME" \
        --arg db_login "$DB_USER" \
        --arg db_pass "$DB_PASSWORD" \
        --arg admin_login "$ADMIN_LOGIN" \
        --arg admin_pass "$ADMIN_PASSWORD" \
        '{
            web_path: $web_path,
            web_url: $web_url,
            check_db: "0",
            language: "ru",
            db_ip: $db_ip,
            db_port: $db_port,
            db_name: $db_name,
            db_login: $db_login,
            db_pass: $db_pass,
            admin_login: $admin_login,
            admin_pass: $admin_pass,
            admin_allowed_ip: "",
            lic_accept: "1"
        }')

    INSTALL_RC=0

    dotnet "$INSTALL_DIR/MikroBILL.dll" /SILENT_INSTALL="$INSTALL_JSON" || INSTALL_RC=$?

    echo "Silent install finished with rc=$INSTALL_RC"

    if [ -f /var/MikroBILL/bin/MikroBILL.dll ]; then
        printf '%s' "${MB_CHANNEL_NEXT:-$MB_VERSION}" > /var/MikroBILL/mb_channel
        if [ -n "$LOCAL_ZIP" ]; then
            rm -f "${WEB_DIR}/web.ver"   # web-файлы ЛК обновятся из нового дистрибутива (блок 06)
            rm -f "$LOCAL_ZIP"
            echo "Installer zip consumed and removed: $LOCAL_ZIP"
        fi
    else
        echo "FATAL: MikroBILL silent install did not produce /var/MikroBILL/bin/MikroBILL.dll"
        exit 1
    fi

    sleep 5
fi

# ------------------------------------------------------------------------------
# 06. Копирование web-файлов и прав.
# ------------------------------------------------------------------------------
if [ -d /var/MikroBILL/bin/web ] && [ ! -f "${WEB_DIR}/web.ver" ]; then
    cp -rT /var/MikroBILL/bin/web "${WEB_DIR}" || true
fi

mkdir -p "$WEB_DIR"/payin "$WEB_DIR"/actionin "$WEB_DIR"/news "$WEB_DIR"/tvin

for d in payin actionin news tvin; do
    mkdir -p "${WEB_DIR}/$d"
    chmod -R a=rwx "${WEB_DIR}/$d" 2>/dev/null || true
done

chown -R www-data:www-data "${WEB_DIR}" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 07. Финальная проверка ядра.
# ------------------------------------------------------------------------------
if [ ! -f /var/MikroBILL/bin/MikroBILL.dll ]; then
    echo "FATAL: installed core not found"
    exit 1
fi
