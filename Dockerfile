FROM ubuntu:24.04

# --- Версия обвязки: передаётся из workflow (build-args) ---
ARG VERSION=0.0.0-dev
ARG GIT_SHA=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="mikrobill-full" \
      org.opencontainers.image.description="MikroBILL wrapper for MikroTik RouterOS 7 (online mode)" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${GIT_SHA}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.source="https://github.com/efkot-dev/mikrobill-full"

ENV DEBIAN_FRONTEND=noninteractive \
    DOTNET_ROOT=/usr/share/dotnet \
    PATH=/usr/share/dotnet:$PATH \
    LANG=C.UTF-8

# 1. Базовые утилиты + репозиторий PHP (Sury = официальное зеркало ondrej/php)
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl wget unzip jq openssl \
    && install -d /etc/apt/keyrings \
    && curl -fsSL https://packages.sury.org/php/apt.gpg -o /etc/apt/keyrings/sury-php.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/sury-php.gpg] https://packages.sury.org/php/ noble main" > /etc/apt/sources.list.d/sury-php.list \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
            /var/cache/apt/archives \
            /var/cache/apt/archives/partial \
            /usr/share/doc \
            /usr/share/man \
            /usr/share/locale/*

# 2. MariaDB, Apache, PHP 8.4 + модули по официальным требованиям MikroBILL
RUN apt-get update && apt-get install -y --no-install-recommends \
    mariadb-server mariadb-client \
    apache2 \
    php8.4 php8.4-cli libapache2-mod-php8.4 \
    php8.4-mysql php8.4-curl php8.4-mbstring php8.4-xml php8.4-gmp php8.4-common \
    php8.4-gd php8.4-zip php8.4-intl \
    cron \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
            /var/cache/apt/archives \
            /var/cache/apt/archives/partial \
            /usr/share/doc \
            /usr/share/man \
            /usr/share/locale/* \
    && php -m | grep -qi '^exif$'

# Настройка PHP и Apache.
RUN set -eux; \
    for ini in /etc/php/8.4/apache2/php.ini /etc/php/8.4/cli/php.ini; do \
        if [ -f "$ini" ]; then \
            sed -i -E 's/^extension=(curl|mbstring|openssl|pdo|pdo_mysql|mysqli|mysqlnd|sodium|gmp|gd|zip|xml)$/;extension=\1 ; loaded via conf.d or built-in/' "$ini"; \
            sed -i 's/^memory_limit = .*/memory_limit = 256M/' "$ini"; \
            sed -i 's/^upload_max_filesize = .*/upload_max_filesize = 64M/' "$ini"; \
            sed -i 's/^post_max_size = .*/post_max_size = 64M/' "$ini"; \
        fi; \
    done; \
    a2enmod php8.4 2>/dev/null || true; \
    a2enmod rewrite ssl headers; \
    sed -i 's/AllowOverride None/AllowOverride All/g' /etc/apache2/apache2.conf; \
    echo "ServerName localhost" > /etc/apache2/conf-available/servername.conf; \
    a2enconf servername; \
    mkdir -p \
        /var/www/html \
        /var/www/letsencrypt/.well-known/acme-challenge \
        /var/run/mysqld \
        /var/MikroBILL/cert \
        /var/MikroBILL/secrets; \
    chown -R mysql:mysql /var/run/mysqld; \
    chown -R www-data:www-data /var/www

# Локали: данные в образе, выбор на старте через MB_LOCALE (00-common).
RUN apt-get update && apt-get install -y --no-install-recommends locales \
    && printf 'ru_RU.UTF-8 UTF-8\nen_US.UTF-8 UTF-8\n' > /etc/locale.gen \
    && locale-gen \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives \
       /usr/share/i18n/charmaps /usr/share/i18n/locales

# Тюнинг под роутер: OPcache (interned strings), лимиты PHP и prefork MPM.
# Без этого interned_strings_buffer=8 забивается под 100%, а prefork со 150
# воркерами mod_php способен выесть RAM контейнера вместе с биллингом.
RUN set -eux; \
    printf '%s\n' \
        'opcache.interned_strings_buffer=16' \
        'opcache.max_accelerated_files=20000' \
        'opcache.revalidate_freq=60' \
        'max_execution_time=300' \
        'max_input_vars=3000' \
        > /etc/php/8.4/apache2/conf.d/99-mikrobill.ini; \
    sed -i -E \
        -e 's/^[[:space:]]*StartServers[[:space:]].*/    StartServers 2/' \
        -e 's/^[[:space:]]*MinSpareServers[[:space:]].*/    MinSpareServers 2/' \
        -e 's/^[[:space:]]*MaxSpareServers[[:space:]].*/    MaxSpareServers 5/' \
        -e 's/^[[:space:]]*MaxRequestWorkers[[:space:]].*/    MaxRequestWorkers 15/' \
        -e 's/^[[:space:]]*MaxConnectionsPerChild[[:space:]].*/    MaxConnectionsPerChild 1000/' \
        /etc/apache2/mods-available/mpm_prefork.conf

# .NET 6 ASP.NET Core runtime
RUN curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh && \
    chmod +x /tmp/dotnet-install.sh && \
    /tmp/dotnet-install.sh --channel 6.0 --runtime aspnetcore --install-dir /usr/share/dotnet && \
    ln -s /usr/share/dotnet/dotnet /usr/local/bin/dotnet && \
    rm /tmp/dotnet-install.sh

# WP-CLI для установки/обновления WordPress
RUN curl -fsSL -o /usr/local/bin/wp \
      https://github.com/wp-cli/wp-cli/releases/download/v2.12.0/wp-cli-2.12.0.phar && \
    echo "ce34ddd838f7351d6759068d09793f26755463b4a4610a5a5c0a97b68220d85c  /usr/local/bin/wp" | sha256sum -c - && \
    chmod +x /usr/local/bin/wp

# --- Паспорт сборки обвязки: версия/коммит/дата + версии компонентов ---
RUN set -eux; \
    { \
      echo "version=${VERSION}"; \
      echo "git_sha=${GIT_SHA}"; \
      echo "build_date=${BUILD_DATE}"; \
      echo "ubuntu=$(. /etc/os-release; echo "$PRETTY_NAME")"; \
      echo "php=$(php -r 'echo PHP_VERSION;')"; \
      echo "dotnet=$(dotnet --list-runtimes | grep -m1 'Microsoft.AspNetCore.App 6' | awk '{print $2}')"; \
      echo "mariadb=$(dpkg-query -W -f='${Version}' mariadb-server)"; \
      echo "apache=$(dpkg-query -W -f='${Version}' apache2)"; \
      echo "wp_cli=$(wp --version --allow-root | awk '{print $2}')"; \
    } > /opt/mikrobill-build-info; \
    cat /opt/mikrobill-build-info

COPY modules/ /opt/mikrobill-modules/

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# Healthcheck исполняют и Docker, и RouterOS >=7.22.
# Порт MikroREMOTE берём из лога ядра: бекап может нести нестандартный порт
# (напр. 7404), ядро печатает "MikroREMOTE port set to: N" при каждом старте.
# start-period 600s покрывает первый старт: скачивание MikroBILL (до 600s) + WP.
# Порт вниз при «systemctl stop mikrobill» — unhealthy честен.
RUN cat > /usr/local/bin/mikrobill-healthcheck <<'HC_EOF' && chmod +x /usr/local/bin/mikrobill-healthcheck
#!/bin/bash
# Последняя строка "MikroREMOTE port set to: N" из лога; tac+grep -m1 читает с конца.
P=$(tac /mikrobill-data/entrypoint.log 2>/dev/null \
    | grep -m1 -o 'MikroREMOTE port set to: [0-9]\+' \
    | grep -o '[0-9]\+')
case "$P" in ''|*[!0-9]*) P=7402 ;; esac
timeout 5 bash -c "</dev/tcp/127.0.0.1/$P"
HC_EOF

HEALTHCHECK --interval=30s --timeout=10s --start-period=600s --retries=3 \
  CMD /usr/local/bin/mikrobill-healthcheck

EXPOSE 80 443 7402 3306

ENTRYPOINT ["/entrypoint.sh"]
