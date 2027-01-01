#!/bin/bash
# ==============================================================================
# 07-mikrobill-supervisor.sh
#
# Супервизор процесса MikroBILL.
# Container-stop передаётся переменной (trap и цикл в одном shell), а не файлом:
# файл переживал stop/start в RouterOS и убивал следующий boot.
# TERM подтверждён штатным для ядра ("Shuting down MikroBILL...").
#
# Блоки:
# 01. Инициализация состояния супервизора.
# 02. Обработка сигналов остановки контейнера.
# 02b. Проброс логов Apache на mount (для fail2ban на хосте).
# 03. Основной цикл супервизора.
# 04. Обработка явной остановки сервиса.
# 05. Запуск ядра MikroBILL.
# 06. Анализ причины завершения.
# 07. Перезапуск с паузой.
# ==============================================================================

# ------------------------------------------------------------------------------
# 01. Инициализация состояния супервизора.
# ------------------------------------------------------------------------------
MB_PID=""
MB_CONTAINER_STOP=0

# ------------------------------------------------------------------------------
# 02. Обработка сигналов остановки контейнера.
# ------------------------------------------------------------------------------
request_container_stop() {
    echo "Signal received, stopping container entrypoint"
    MB_CONTAINER_STOP=1

    # ---- 1. Ядро MikroBILL: TERM подтверждён штатным ("Shuting down MikroBILL...").
    if [ -n "${MB_PID:-}" ]; then
        kill -TERM "$MB_PID" 2>/dev/null || true
    fi

    # ---- 2. Чистый shutdown MariaDB.
    #     Ubuntu 24.04 = MariaDB 10.11: демон mariadbd (mysqld — legacy-симлинк),
    #     поэтому проверяем ОБА имени, иначе pidof mysqld пусто и shutdown пропускается.
    if command -v mysqladmin >/dev/null 2>&1 && pidof mariadbd mysqld >/dev/null 2>&1; then
        echo "Shutting down MariaDB cleanly..."
        timeout 10s mysqladmin -uroot shutdown 2>/dev/null || true

        # ---- 3. Ждём ФАКТИЧЕСКОГО выхода демона: mysqladmin возвращается раньше,
        #     чем mariadbd закроет таблицы. Выйдем из PID1 раньше — RouterOS добьёт
        #     mariadbd по SIGKILL, и таблицы останутся "not closed properly".
        #     10s + 30s = 40s < stop-time=60s (см. index.html / RouterOS).
        _mb_i=0
        while pidof mariadbd mysqld >/dev/null 2>&1 && [ "$_mb_i" -lt 30 ]; do
            sleep 1
            _mb_i=$((_mb_i + 1))
        done
    fi
    # apache не трогаем: таблицы закрывает mariadbd, а не apache
}

trap request_container_stop TERM INT

# ------------------------------------------------------------------------------
# 02b. Проброс логов Apache на mount.
#      Реальные файлы пишет Apache; tail -F переживает rotate/graceful.
#      -n 0: историю не дублируем, только новые строки (fail2ban читает mount).
#      Стандартные файлы создаём заранее: при ENABLE_WP=0 Apache поднимает ядро
#      позже, и glob на пустом каталоге не поймал бы ничего.
#      MySQL error-log (*.err) и так в datadir на mount — проброс не нужен.
# ------------------------------------------------------------------------------
if [ "${MB_LOG_TAILS:-0}" != "1" ] && [ "${MB_WEB:-1}" != "0" ]; then
    export MB_LOG_TAILS=1
    mkdir -p /mikrobill-data/logs
    touch /var/log/apache2/error.log /var/log/apache2/access.log \
          /var/log/apache2/other_vhosts_access.log 2>/dev/null || true
    for _mb_lf in /var/log/apache2/*access.log; do
        [ -f "$_mb_lf" ] || continue
        tail -n 0 -F "$_mb_lf" >> /mikrobill-data/logs/apache-access.log 2>/dev/null &
    done
    for _mb_lf in /var/log/apache2/*error.log; do
        [ -f "$_mb_lf" ] || continue
        tail -n 0 -F "$_mb_lf" >> /mikrobill-data/logs/apache-error.log 2>/dev/null &
    done
    echo "Apache log tails started -> /mikrobill-data/logs/"
fi

# ------------------------------------------------------------------------------
# 03. Основной цикл супервизора.
# ------------------------------------------------------------------------------
while true; do
    if [ "$MB_CONTAINER_STOP" = 1 ]; then
        echo "Container stop requested, exiting entrypoint"
        exit 0
    fi

    # --------------------------------------------------------------------------
    # 04. Обработка явной остановки сервиса.
    # --------------------------------------------------------------------------
    if [ -f "$STOP_FLAG" ]; then
        echo "MikroBILL service stopped by request. Waiting for 'systemctl start mikrobill'..."
        rm -f "$STOP_FLAG" "$RESTART_FLAG"

        while [ ! -f "$START_FLAG" ] && [ "$MB_CONTAINER_STOP" != 1 ]; do
            sleep 2
        done

        if [ "$MB_CONTAINER_STOP" = 1 ]; then
            echo "Container stop requested while service was stopped, exiting entrypoint"
            exit 0
        fi

        rm -f "$START_FLAG"
    fi

    rm -f "$RESTART_FLAG" "$STOP_FLAG" "$START_FLAG"

    START_TS=$(date +%s)

    # --------------------------------------------------------------------------
    # 05. Запуск ядра MikroBILL.
    # --------------------------------------------------------------------------
    echo "Starting: dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER"

    dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER &
    MB_PID=$!

    echo "$MB_PID" > "$PIDFILE"

    wait "$MB_PID"
    RC=$?

    MB_PID=""
    rm -f "$PIDFILE"

    END_TS=$(date +%s)
    RUNTIME=$((END_TS - START_TS))

    # --------------------------------------------------------------------------
    # 06. Анализ причины завершения.
    # --------------------------------------------------------------------------
    if [ "$MB_CONTAINER_STOP" = 1 ]; then
        echo "Container stop requested after MikroBILL exit, exiting entrypoint"
        exit 0
    fi

    if [ -f "$RESTART_FLAG" ]; then
        echo "MikroBILL restart requested via systemctl shim; restarting process..."
        rm -f "$RESTART_FLAG"
        sleep 2
        continue
    fi

    if [ -f "$STOP_FLAG" ]; then
        echo "MikroBILL stop requested via systemctl shim"
        continue
    fi

    # --------------------------------------------------------------------------
    # 07. Перезапуск с паузой.
    # --------------------------------------------------------------------------
    echo "MikroBILL exited with rc=$RC after ${RUNTIME}s; restarting in 5s"
    sleep 5
done
