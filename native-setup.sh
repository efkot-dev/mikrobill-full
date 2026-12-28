#!/bin/bash
# ==============================================================================
# native-setup.sh — оркестратор native-таргета (Debian без Docker).
# Source-ит модули 00, 03, 04, 06, 05 — порядок как в entrypoint (06 ДО 05:
# установщик MikroBILL ставит acme.sh, к 05 он уже есть).
# НЕ используются: 01 (shims не нужны — настоящий systemd), 02 (binds делает
# deploy-native.sh + fstab), 07 (супервизор заменяет mikrobill.service).
# Запускается деплоем и при каждой загрузке (mikrobill-setup.service, oneshot).
# ==============================================================================
set -u

DATA="/mikrobill-data"
MODULE_DIR="/opt/mikrobill-modules"
MARKER="$DATA/native.env"

[ -r "$MARKER" ] || { echo "FATAL: нет $MARKER — сначала deploy-native.sh"; exit 1; }
# shellcheck disable=SC1090
. "$MARKER"

export MB_NATIVE=1
export MB_HOST_NETWORK=1
export TZ="${TZ:-UTC}"
export DOTNET_ROOT=/usr/share/dotnet
export PATH="/usr/share/dotnet:$PATH"

if [ "${MB_LOG_SET:-0}" != "1" ]; then
    export MB_LOG_SET=1
    mkdir -p "$DATA"
    exec > >(tee -a "$DATA/setup.log") 2>&1
fi

echo "=== native setup started at $(date) ==="

[ -d "$MODULE_DIR" ] || { echo "FATAL: нет $MODULE_DIR"; exit 1; }

for m in 00-common.sh 03-secrets.sh 04-mariadb.sh 06-mikrobill-install.sh 05-web.sh; do
    [ -f "$MODULE_DIR/$m" ] || { echo "FATAL: модуль не найден: $MODULE_DIR/$m"; exit 1; }
    echo "--- Loading module: $m ---"
    # shellcheck disable=SC1090
    . "$MODULE_DIR/$m"
done

echo "=== native setup finished at $(date) ==="
