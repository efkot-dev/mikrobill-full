#!/bin/bash
# ==============================================================================
# MikroBILL undeploy-native для Debian 13. Удаляет ТОЛЬКО проектное.
# Пакеты/локали/чужие конфиги НЕ трогаем. apache2/mariadb кратко останавливаются
# для снятия bind (на совмещённом хосте делай в окно), затем стартуют обратно.
# Флаги: --yes (без вопросов), --keep-data (данные оставить).
# ==============================================================================
set -u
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

# 01. Свои юниты и runtime-env.
systemctl disable --now mikrobill.service mikrobill-setup.service 2>/dev/null || true
rm -f /etc/systemd/system/mikrobill.service /etc/systemd/system/mikrobill-setup.service \
      /etc/systemd/system/mariadb.service.d/10-mikrobill-mounts.conf \
      /etc/systemd/system/apache2.service.d/10-mikrobill-mounts.conf 2>/dev/null || true
rm -rf /etc/mikrobill 2>/dev/null || true
systemctl daemon-reload 2>/dev/null || true

# 02. Bind mounts и fstab (только свои строки).
systemctl stop apache2 mariadb 2>/dev/null || true
for dst in /var/lib/mysql /var/www/html /var/MikroBILL /root/.acme.sh /etc/apache2/cert; do
    umount "$dst" 2>/dev/null || true
done
sed -i '\|^# mikrobill-native binds$|d
\|^/mikrobill-data/mysql /var/lib/mysql none bind 0 0$|d
\|^/mikrobill-data/web /var/www/html none bind 0 0$|d
\|^/mikrobill-data/data /var/MikroBILL none bind 0 0$|d
\|^/mikrobill-data/acme /root/.acme.sh none bind 0 0$|d
\|^/mikrobill-data/cert /etc/apache2/cert none bind 0 0$|d' /etc/fstab 2>/dev/null || true

# 03. Свои конфиги PHP/Apache/MariaDB, include и Listen-маркер 05.
rm -f /etc/php/8.4/apache2/conf.d/99-mikrobill.ini /etc/php/8.4/cli/conf.d/99-mikrobill.ini \
      /etc/mysql/mariadb.conf.d/99-mikrobill.cnf 2>/dev/null || true
a2disconf mikrobill mikrobill-mpm >/dev/null 2>&1 || true
rm -f /etc/apache2/conf-available/mikrobill.conf /etc/apache2/conf-available/mikrobill-mpm.conf 2>/dev/null || true
sed -i '\|^# MikroBILL WordPress (modules/05-web.sh)$|d
\|^IncludeOptional /mikrobill-data/apache/\*\.conf$|d' /etc/apache2/apache2.conf 2>/dev/null || true
sed -i -E 's/^([[:space:]]*)# (Listen[[:space:]]+([^[:space:]]*:)?443([[:space:]].*)?) # owned by mb-wp.conf$/\1\2/' \
    /etc/apache2/ports.conf 2>/dev/null || true

# 04. Свои строки root-crontab (acme + wp-cron), чужие не трогаем.
if crontab -l >/dev/null 2>&1; then
    crontab -l 2>/dev/null | grep -v 'acme.sh --cron' | grep -v 'wp cron event run' | crontab - 2>/dev/null || true
fi

# 05. Модули, оркестратор, паспорт, установщик, .NET и wp-cli (проектные файлы).
rm -rf /opt/mikrobill-modules /opt/mikrobill-installer /usr/share/dotnet 2>/dev/null || true
rm -f /opt/mikrobill-native-setup.sh /opt/mikrobill-build-info \
      /usr/local/bin/dotnet /usr/local/bin/wp 2>/dev/null || true

# 06. Своя nft-таблица и include, свои jail/filter (как undeploy.sh).
nft destroy table inet mikrobill 2>/dev/null || true
rm -f "$NFT_FILE" 2>/dev/null || true
if [ -f /etc/nftables.conf ]; then
    sed -i '\|^include "/etc/nftables.d/mikrobill.nft"$|d' /etc/nftables.conf 2>/dev/null || true
    sed -i '\|^# MikroBILL rate-limit$|d' /etc/nftables.conf 2>/dev/null || true
fi
rm -f /etc/fail2ban/jail.d/mikrobill.local /etc/fail2ban/jail.d/mikrobill-mysql.local \
      /etc/fail2ban/filter.d/mikrobill.conf 2>/dev/null || true
fail2ban-client reload 2>/dev/null || true

# 07. Системные сервисы обратно на штатные пути.
systemctl start mariadb apache2 2>/dev/null || true

# 08. Данные: безопасный дефолт как в undeploy.sh.
if [ "$KEEP_DATA" = "1" ]; then
    echo "данные оставлены: $DATA"
elif [ "$YES" = "1" ]; then
    rm -rf "$DATA" 2>/dev/null || true
elif [ -t 0 ]; then
    read -r -p "Удалить ВСЕ данные $DATA? yes/N: " ans < /dev/tty
    if [ "$ans" = "yes" ]; then rm -rf "$DATA" 2>/dev/null || true; else echo "данные оставлены: $DATA"; fi
else
    echo "нет tty и нет --yes — данные оставлены: $DATA"
fi

echo "undeploy-native завершён. Пакеты, локали, чужие nft/jail не тронуты."
