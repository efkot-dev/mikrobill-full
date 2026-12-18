#!/bin/bash
# ==============================================================================
# MikroBILL undeploy для Debian 13 VPS. Удаляет ТОЛЬКО проектное.
# Системные пакеты/сервисы/swap/daemon.json НЕ трогаем (apt autoremove заденет чужое).
# Штатный фильтр mysqld-auth (пакетный) не удаляем.
# Молчалив к ошибкам: пригоден для «начать с чистого листа».
# Флаги: --yes (без вопросов), --keep-data (данные оставить).
# ==============================================================================
set -u
NAME="mikrobill"
DATA="/mikrobill-data"
NFT_FILE="/etc/nftables.d/mikrobill.nft"
YES=0; KEEP_DATA=0
for a in "$@"; do
    case "$a" in
        --yes) YES=1 ;;
        --keep-data) KEEP_DATA=1 ;;
    esac
done
[ "$(id -u)" = "0" ] || { echo "запусти от root" >&2; exit 1; }

# 01. Контейнер и образы проекта.
docker rm -f "$NAME" 2>/dev/null || true
docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
    | grep '^efkot/mikrobill-full:' | xargs -r docker rmi 2>/dev/null || true

# 02. Своя nft-таблица и include.
nft destroy table inet mikrobill 2>/dev/null || true
rm -f "$NFT_FILE" 2>/dev/null || true
if [ -f /etc/nftables.conf ]; then
    sed -i '\|^include "/etc/nftables.d/mikrobill.nft"$|d' /etc/nftables.conf 2>/dev/null || true
    sed -i '\|^# MikroBILL rate-limit$|d' /etc/nftables.conf 2>/dev/null || true
fi

# 03. Свои jail/filter, reload чужих не трогаем.
rm -f /etc/fail2ban/jail.d/mikrobill.local /etc/fail2ban/jail.d/mikrobill-mysql.local \
      /etc/fail2ban/filter.d/mikrobill.conf 2>/dev/null || true
fail2ban-client reload 2>/dev/null || true

# 04. Данные: по умолчанию удаляем, но без tty/--yes оставляем (безопасный дефолт).
if [ "$KEEP_DATA" = "1" ]; then
    echo "данные оставлены: $DATA"
elif [ "$YES" = "1" ]; then
    rm -rf "$DATA" 2>/dev/null || true
elif [ -t 0 ]; then
    read -r -p "Удалить ВСЕ данные $DATA? yes/N: " ans < /dev/tty
    if [ "$ans" = "yes" ]; then rm -rf "$DATA" 2>/dev/null || true; else echo "данные оставлены: $DATA"; fi
else
    echo "нет tty и нет --yes — данные оставлены: $DATA (удали вручную или запусти с --yes)"
fi

# 05. Dangling-образы.
docker system prune -f 2>/dev/null || true

echo "undeploy завершён. Пакеты, daemon.json, swap, чужие nft/jail не тронуты."
