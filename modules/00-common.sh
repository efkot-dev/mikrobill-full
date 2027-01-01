#!/bin/bash

# ==============================================================================
# 00-common.sh
#
# Общие переменные и функции для всех модулей.
# Этот файл подключается через source и не должен запускаться отдельно.
#
# Блоки:
# 01. Общие каталоги
# 02. Переменные базы данных и администратора
# 03. Флаги управления процессом MikroBILL
# 04. Вспомогательные функции
# 05. Сеть контейнера
# 06. Проверка сети с ретраями
# 07. Паспорт сборки обвязки
# 08. Локаль процессов. Данные в образе
# 09. Автоопределение малой памяти
# ==============================================================================

# ------------------------------------------------------------------------------
# 01. Общие каталоги.
# ------------------------------------------------------------------------------
WEB_DIR="${WEB_DIR:-/var/www/html}"
SECRET_DIR="${SECRET_DIR:-/mikrobill-data/secrets}"
INSTALL_DIR="${INSTALL_DIR:-/opt/mikrobill-installer}"

DATA_DIR="${DATA_DIR:-/mikrobill-data/data}"
MYSQL_DIR="${MYSQL_DIR:-/mikrobill-data/mysql}"
WEB_DATA_DIR="${WEB_DATA_DIR:-/mikrobill-data/web}"

# ------------------------------------------------------------------------------
# 02. Переменные базы данных и администратора.
# ------------------------------------------------------------------------------
DB_NAME="${DB_NAME:-mikrobill}"
DB_USER="${DB_USER:-mikrobill}"
ADMIN_LOGIN="${ADMIN_LOGIN:-Admin}"
MB_VERSION="${MB_VERSION:-stable}"

# ------------------------------------------------------------------------------
# 03. Флаги управления процессом MikroBILL.
#     Используются systemctl shim и супервизором.
# ------------------------------------------------------------------------------
RESTART_FLAG="${RESTART_FLAG:-/var/run/mikrobill.restart}"
STOP_FLAG="${STOP_FLAG:-/var/run/mikrobill.stop}"
START_FLAG="${START_FLAG:-/var/run/mikrobill.start}"
PIDFILE="${PIDFILE:-/var/run/mikrobill.pid}"

# ------------------------------------------------------------------------------
# 03b. Чистка протухшего IPC на старте.
# В RouterOS /run — часть root-dir и переживает stop/start. Флаги и pid —
# внутрисессионный IPC shim<->супервизор, между boot они не нужны: Чистим каждый boot.

# ------------------------------------------------------------------------------
rm -f "$RESTART_FLAG" "$STOP_FLAG" "$START_FLAG" "$PIDFILE"

# ------------------------------------------------------------------------------
# 04. Вспомогательные функции.
# ------------------------------------------------------------------------------

# Проверяет, является ли путь точкой монтирования.
is_mounted() {
    local path="$1"

    if mountpoint -q "$path" 2>/dev/null; then
        return 0
    fi

    awk -v d="$path" '$2 == d {found=1} END {exit !found}' /proc/mounts 2>/dev/null
}

# Делает bind mount каталога.
# Если цель уже смонтирована, повторно не монтирует.
# Если цель является симлинком, удаляет симлинк.
bind_dir() {
    local src="$1"
    local dst="$2"

    if [ -L "$dst" ]; then
        echo "Removing symlink: $dst"
        rm -f "$dst"
    fi

    mkdir -p "$src" "$dst"

    if is_mounted "$dst"; then
        echo "Already mounted: $dst"
        return 0
    fi

    if ! mount --bind "$src" "$dst"; then
        echo "FATAL: cannot bind mount $src -> $dst"
        exit 1
    fi

    echo "Bind mounted: $src -> $dst"
}

# Экранирует одинарные кавычки для SQL.
sql_escape() {
    printf '%s' "$1" | sed "s/'/''/g"
}
# ------------------------------------------------------------------------------
# 05. Сеть контейнера.
#
# В RouterOS интерфейс внутри контейнера называется как veth на роутере
# (например, veth-mikrobill), в обычном docker — обычно eth0. По имени не
# привязываемся: берём первый интерфейс с глобальным IPv4.
# Заданные вручную CONTAINER_IP/CONTAINER_MASK имеют приоритет.
# ------------------------------------------------------------------------------
MB_IFACE="${MB_IFACE:-}"

if [ -z "${CONTAINER_IP:-}" ] || [ -z "${CONTAINER_MASK:-}" ]; then
    _mb_ifline=$(ip -4 -o addr show scope global 2>/dev/null | head -1)

    if [ -n "$_mb_ifline" ]; then
        MB_IFACE=$(printf '%s' "$_mb_ifline" | awk '{print $2}')
        _mb_ifaddr=$(printf '%s' "$_mb_ifline" | awk '{print $4}')
        CONTAINER_IP="${CONTAINER_IP:-${_mb_ifaddr%%/*}}"
        CONTAINER_MASK="${CONTAINER_MASK:-${_mb_ifaddr##*/}}"
    else
        CONTAINER_IP="${CONTAINER_IP:-$(hostname -i 2>/dev/null | awk '{print $1}')}"
        CONTAINER_MASK="${CONTAINER_MASK:-32}"
    fi

    echo "Network: iface=${MB_IFACE:-unknown} ip=${CONTAINER_IP:-unknown}/${CONTAINER_MASK:-unknown}"
fi

# ------------------------------------------------------------------------------
# 06. Проверка сети с ретраями.
#
# "Сеть есть" = получен ЛЮБОЙ HTTP-ответ (даже 404/403/5xx).
# "Сети нет" = только транспортный сбой: DNS/TCP/TLS/timeout (http_code=000).
# ------------------------------------------------------------------------------
wait_for_network() {
    local url="${1:-https://mikro-bill.com}" timeout=10 retries=12 delay=5 i code
    for ((i=1; i<=retries; i++)); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$timeout" "$url" 2>/dev/null || true)
        if [ -n "$code" ] && [ "$code" != "000" ]; then
            return 0
        fi
        echo "Network not ready ($i/$retries), retrying in ${delay}s..."
        sleep "$delay"
    done
    echo "ERROR: No network after ${retries} retries"
    return 1
}
# ------------------------------------------------------------------------------
# 07. Паспорт сборки обвязки → на диск роутера (читает check.rsc).
# Источник — файл из образа; перезаписываем при каждом старте, идемпотентно.
# ------------------------------------------------------------------------------
BUILD_INFO_SRC="${BUILD_INFO_SRC:-/opt/mikrobill-build-info}"
BUILD_INFO_DST="${BUILD_INFO_DST:-/mikrobill-data/build-info.txt}"

if [ -f "$BUILD_INFO_SRC" ]; then
    if cp -f "$BUILD_INFO_SRC" "$BUILD_INFO_DST" 2>/dev/null; then
        echo "build-info: wrapper $(sed -n 's/^version=//p' "$BUILD_INFO_SRC")"
    fi
fi

# 08. Локаль процессов. Данные в образе, тут только выбор.
# .NET: LC_ALL/LC_MESSAGES/LANG → ru_RU.UTF-8 = ru-RU (ICU уже есть).
MB_LOCALE="${MB_LOCALE:-ru_RU.UTF-8}"

_mb_loc=$(printf '%s' "$MB_LOCALE" | tr '[:upper:]' '[:lower:]' | sed 's/utf-8$/utf8/')
if locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -qxF "$_mb_loc"; then
    export LANG="$MB_LOCALE"
    export LC_NUMERIC=C.UTF-8   # shell/awk парсят числа с точкой; .NET это не мешает
    echo "Locale: $MB_LOCALE"
else
    export LANG=C.UTF-8
    echo "WARN: MB_LOCALE='$MB_LOCALE' не сгенерирована в образе, fallback C.UTF-8"
fi

# ------------------------------------------------------------------------------
# 09. Автоопределение малой памяти: effective = min(MemTotal, cgroup limit).
#     RouterOS-контейнер видит хостовый /proc/meminfo; cgroup может быть "max".
#     MB_LOW_RAM из env имеет приоритет (0/1), иначе порог <= 1 GiB.
# ------------------------------------------------------------------------------
_mb_mem_kb=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)
_mb_eff=$(( ${_mb_mem_kb:-0} * 1024 ))
for _mb_cg in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory/memory.limit_in_bytes; do
    if [ -r "$_mb_cg" ]; then
        _mb_lim=$(cat "$_mb_cg" 2>/dev/null || true)
        case "${_mb_lim:-}" in
            ''|*[!0-9]*) : ;;
            *) if [ "$_mb_lim" -lt "$_mb_eff" ]; then _mb_eff="$_mb_lim"; fi ;;
        esac
    fi
done
if [ -z "${MB_LOW_RAM:-}" ]; then
    if [ "$_mb_eff" -gt 0 ] && [ "$_mb_eff" -le 1073741824 ]; then
        MB_LOW_RAM=1
    else
        MB_LOW_RAM=0
    fi
fi
export MB_LOW_RAM
echo "Memory: effective=$(( _mb_eff / 1048576 )) MB, MB_LOW_RAM=$MB_LOW_RAM"
if [ "$MB_LOW_RAM" = "1" ]; then
    # .NET: workstation GC + потолок кучи 256M — ядро MikroBILL укладывается.
    export DOTNET_gcServer=0
    export DOTNET_gcConcurrent=0
    export DOTNET_GCConserveMemory=5
    export DOTNET_GCHeapHardLimit=0x10000000
fi
