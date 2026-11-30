# AGENTS.md — MikroBILL full: контекст проекта для LLM

> **Читать первым в каждом новом чате.** Здесь: что за проект, где что лежит,
> как собирается/стартует, как выходят релизы, куда класть код и что ломать нельзя.
> Repo: https://github.com/efkot-dev/mikrobill-full · ветка `main` · Pages-конфигуратор: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Источник истины и порядок чтения

Приоритет: **код > AGENTS.md > README.md**. README описывает идею и может отставать (см. §12).

Обязательно прочитать перед изменениями (raw, ветка `main`):

| Файл | Ссылка |
|---|---|
| `Dockerfile` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/Dockerfile |
| `entrypoint.sh` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/entrypoint.sh |
| `.github/workflows/auto-release.yml` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/.github/workflows/auto-release.yml |
| `.github/workflows/wp-bundle.yml` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/.github/workflows/wp-bundle.yml |
| модуль, который правишь | `.../main/modules/<NN>-*.sh` |

Карта файлов: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`
Нет сети → просить пользователя вставить содержимое, **не угадывать**.

Задачи про SSL/домены требуют дополнительно §16–§17: сертификатом владеет **ядро**, обвязка — только потребитель.

---

## 1. TL;DR

**MikroBILL** (сторонний биллинг для MikroTik, сайт mikro-bill.com) упакован в **один Docker-образ**,
который крутится **внутри MikroTik RouterOS 7** (`/container`, не Docker Engine).
Этот репозиторий — не сам биллинг, а **обвязка**: образ + оркестратор старта + генератор RouterOS-скриптов + авто-релизы.

- Внутри образа: Ubuntu 24.04, MariaDB, Apache 2.4 + PHP 8.4 (Sury), .NET 6 ASP.NET Core runtime, WP-CLI 2.12.0, сам MikroBILL.
- Бинарник MikroBILL — проприетарный, тянется с `https://mikro-bill.com/downloads/{stable,beta}`; **в git его нет**.
- Единственная точка монтирования: **`/mikrobill-data`** (папка на диске роутера); всё остальное — bind внутри контейнера.
- Логика старта **модульная**: `entrypoint.sh` (оркестратор) + `modules/00..07` (шаги). Оркестратор лежит **на диске роутера** и правится без пересборки образа; модули лежат **в образе** (или в горячем каталоге на диске, §8).
- Опционально (`ENABLE_WP=1`) поднимается WordPress-визитка оператора **полностью оффлайн** из WP-бандла, вшитого в образ.
- **Сертификаты выпускает ядро** (acme.sh), обвязка их только читает и раскладывает vhosts (§17).
- **Миграций со старых релизов нет**: обновление = repull образа + повторный `setup.rsc` (§16).
- Релизы: ежедневно GitHub Actions → Docker Hub `efkot/mikrobill-full:<DDMMYYYY>` + `latest`.
- Архитектура образа: **только `linux/amd64`** → нужен x86-роутер или CHR. ARM-железо не поддерживается.
- Тестов, линтера и CI-прогонов контейнера в репозитории **нет**. Проверка — только ручной запуск (§13).

---

## 2. Карта репозитория

```
/
├── AGENTS.md                        # этот файл (в образ не попадает: .dockerignore *.md)
├── README.md                        # пользовательское описание (может отставать)
├── Dockerfile                       # сборка образа, 4.1 KB
├── entrypoint.sh                    # ОРКЕСТРАТОР: только загрузка модулей, 4.7 KB
├── modules/                         # ШАГИ СТАРТА, копируются в /opt/mikrobill-modules
│   ├── 00-common.sh                 #   3.4 KB  пути, env-дефолты, is_mounted/bind_dir/sql_escape
│   ├── 01-system-shims.sh           #   6.6 KB  поддельные systemctl/busctl/dbus-send (нет systemd)
│   ├── 02-bind-mounts.sh            #   2.3 KB  5 bind-mount на /mikrobill-data (включая acme/cert)
│   ├── 03-secrets.sh                #   2.4 KB  пароли БД и админа → secrets/
│   ├── 04-mariadb.sh                #   4.9 KB  init datadir, mysqld_safe, права, auto-repair
│   ├── 05-web.sh                    #   29 KB   Apache + WordPress + SSL-vhosts (самый большой)
│   ├── 06-mikrobill-install.sh      #   7.4 KB  silent install / repair ядра MikroBILL
│   └── 07-mikrobill-supervisor.sh   #   4.2 KB  супервизор dotnet MikroBILL.dll /SERVER
├── index.html                       # КОНФИГУРАТОР (GitHub Pages), 48 KB, vanilla JS, ru/en
├── wp-setup.sh                      # LEGACY, логика перенесена в 05; владелец удалит файл сам
├── wp/mikrobill-guard.php           # mu-plugin: ограничения прав в WP-админке
├── .github/workflows/
│   ├── auto-release.yml             #   daily 03:00 UTC → образ + GitHub Release
│   └── wp-bundle.yml                #   weekly Пн 04:00 UTC → wp-bundle-<hash12> Release
├── .dockerignore                    # .git .github *.tar *.docx *.md .env
└── .gitignore                       # stable.zip *.tar .env logs/
```

Ветки: `main`, `add-beta` (историческая).

**Большие файлы** (`index.html`, `05-web.sh`, `wp-bundle.yml`) — читать целиком, только если задача про них.

---

## 3. Как это работает на роутере

```
Пользователь → index.html (Pages, всё считается в браузере)
   ├─ setup.rsc / uninstall.rsc / check.rsc  (+ bootstrap.rsc через приватный Gist)
   ↓ /import на роутере
RouterOS 7:
   /interface/veth veth-mikrobill → bridge (или routed-режим)
   /container/mounts  src=<disk>/mikrobill  dst=/mikrobill-data
   /container/envs    list=mikrobill (DB_*, MB_VERSION, ENABLE_WP, WP_*, CONTAINER_IP/MASK ...)
   /container/add     remote-image=registry-1.docker.io/efkot/mikrobill-full:latest
                      root-dir=<disk>/mikrobill/container
                      entrypoint=/bin/bash  cmd=/mikrobill-data/entrypoint.sh   ← ВАЖНО
   /ip/firewall/nat   dst-address=<белый IP> dst-port=80,443,3306,7402 → IP контейнера
   ↓
Контейнер: bash /mikrobill-data/entrypoint.sh (копия с RAW GitHub, скачана при установке)
   → modules из /opt/mikrobill-modules (или с диска, §8)
   → bind-mounts (mysql, web, data, acme, cert)
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (супервизор = PID 1)
```

**Следствие:** `ENTRYPOINT ["/entrypoint.sh"]` в образе на роутере **не используется** — RouterOS переопределяет его.
Встроенная копия нужна для обычного `docker run` и как fallback; её блок 01 передаёт управление внешней копии на диске.

### Кто владеет Apache-конфигом (проверено на живом контейнере)

| Файл | Владелец | Содержимое |
|---|---|---|
| `/etc/apache2/ports.conf` | Debian + ядро | `Listen 80` активен; **`Listen 443` закомментирован ядром** |
| `/etc/apache2/https.conf` | **ядро** | `Listen 443` + один `<VirtualHost 0.0.0.0:443>`, `ServerName` = домен ЛК, `mikrobill.crt/key/chain` |
| `/etc/apache2/admin.conf` | **ядро** | пустой (0 байт), но подключён |
| `/etc/apache2/apache2.conf` | Debian + ядро + мы | в конце: `Include https.conf`, `Include admin.conf` (**plain Include**, не Optional) и наша строка `IncludeOptional /mikrobill-data/apache/*.conf` |
| `/mikrobill-data/apache/mb-wp.conf` | **мы (`05`)** | весь наш конфиг: global hardening + WP vhosts; перезаписывается каждый старт |

Порядок: наши vhosts читаются **раньше** ядровых (мы дописываем Include в `05`, ядро — позже, в `06`/при старте ядра),
поэтому в нашем сниппете первым на 443 идёт **catch-all с DocumentRoot ядра** — иначе ЛК по IP отдавал бы WordPress.

---

## 4. Точка входа и модули

### `entrypoint.sh` — что он делает (и только это)
1. Если есть `/mikrobill-data/entrypoint.sh` и `MB_ENTRYPOINT_EXTERNAL != 1` → `export MB_ENTRYPOINT_EXTERNAL=1; exec bash` туда (защита от рекурсии).
2. `set -u` — **`set -e` сознательно НЕ используется**, ошибки обрабатываются вручную.
3. Однократно (`MB_LOG_SET`) включает лог: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. Ищет каталог модулей в порядке: `MB_MODULE_DIR` → `/mikrobill-data/modules` → `<dir скрипта>/modules` → `/opt/mikrobill-modules`. Нет → `FATAL`, `exit 1`.
5. `source 00-common.sh` (нет → `FATAL`).
6. Последовательно `source` модулей из **жёстко зашитого массива** `01…07`. Отсутствие любого → `FATAL exit 1`.
7. Если управление вернулось — `exit 1` (нормально никогда не происходит: 07 содержит вечный цикл).

### Модули

| Модуль | Делает | Ключевые пути / особенности |
|---|---|---|
| `00-common.sh` | дефолты путей и env, функции | `is_mounted()`, `bind_dir()`, `sql_escape()` (экранирует только `'`) |
| `01-system-shims.sh` | пишет `/usr/local/bin/systemctl` и копирует в `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`; заглушки `busctl`, `dbus-send` | `apache/httpd` → `apachectl`; `mikrobill` → флаги в `/var/run`; прочее → `exit 0`; `status` → 0/3 |
| `02-bind-mounts.sh` | WARNING если `/mikrobill-data` не mount point; **5 bind-mount**; chown владельцев | `mysql→/var/lib/mysql`, `web→/var/www/html`, `data→/var/MikroBILL`, `acme→/root/.acme.sh`, `cert→/etc/apache2/cert`. Миграций и снятия старых монтирований **нет** |
| `03-secrets.sh` | пароли: env → файл, иначе генерация один раз | `openssl rand -hex 16` (БД) / `12` (админ), `chmod 600`. Миграции из `data/secrets` **нет** |
| `04-mariadb.sh` | `bind-address=0.0.0.0`, `skip-log-bin`, `skip-name-resolve`; init datadir; `mysqld_safe &`; wait ≤60 c; SQL-права; `mysqlcheck --auto-repair` | БД `utf8mb4_unicode_ci`; юзер на `%`, `localhost`, `127.0.0.1`; `REVOKE FILE` |
| `05-web.sh` | Apache + WordPress + SSL-vhosts, 10 блоков (см. ниже) | **никогда не роняет контейнер** — все ошибки мягкие (`return 0 2>/dev/null \|\| exit 0`) |
| `06-mikrobill-install.sh` | детект установки, подготовка stable/beta, `dotnet MikroBILL.dll /SILENT_INSTALL=<json>`, web-файлы, права | JSON: `web_path`, `web_url`, `db_ip=127.0.0.1`, `db_port=3306`, `language=ru`, `lic_accept=1` |
| `07-mikrobill-supervisor.sh` | `trap TERM/INT`; вечный цикл: старт `dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER &`, `wait`, разбор флагов, рестарт через 5 с | пишет `$PIDFILE`; флаги stop/start/restart/container-stop. **Не сбрасывает флаги на старте — известный баг, §12.17** |

### `05-web.sh` подробнее

Блоки: 01 запуск Apache · 02 выход при `ENABLE_WP!=1` · 03 пути/переменные · 04 служебные функции ·
05 секреты и БД WP · 06 сертификат ядра и SAN · 07 режим/base URL/сеть админки · 08 Apache-сниппет ·
09 установка/обновление WP · 10 основной сценарий.

- **Режимы:** `WP_DOMAIN` пуст → **PORT** (`*:8080`, наружу не публикуется); задан → **NAME** (80/443 по имени, `www.` → apex-редирект).
- **Сертификат:** `wp_resolve_cert()` читает `mikrobill.crt/key/chain`, `wp_cert_has_name()` проверяет SAN (включая wildcard). Есть SAN для `WP_DOMAIN` → `WP_CERT=1` и base = `https://`, иначе http.
- **Apache:** один файл `$MB_APACHE_CONF` + одна строка `IncludeOptional` в `apache2.conf`; `configtest` → при провале сниппет уходит в `.bad` (биллинг остаётся живым) → `graceful`/`start` с 3 попытками → проверка `apache_running`.
- **`Listen 443` не пишется никогда** (`mb_listen_count()` только предупреждает). `Listen 8080` — только если активного нет.
- **Hardening и `Require ip` — в глобальном scope**, матчат `^/(wp/)?...`, чтобы закрыть обход через дефолтный vhost ядра (§12.20).
- **HTTP-01:** `Alias /.well-known/acme-challenge/ → $WEB_DIR/.well-known/acme-challenge/` во всех наших vhosts + исключение этого пути из редиректа на https.
- **Логи:** `log()`/`err()` пишут и в stdout (→ `entrypoint.log`), и в `$WP_LOG`.

**Правила шелла здесь (критично):**
- Модули **`source`-ятся**, не запускаются. `exit` в модуле = смерть всего entrypoint. Мягкий выход — `return 0 2>/dev/null || exit 0`.
- Из-за `set -u` любое обращение к unset-переменной убивает старт → **всегда `${VAR:-}`**.
- Каждый модуль самодостаточен и идемпотентен; повторный старт не должен затирать данные.
- Комментарии и структура «Блоки 01…NN» — принятый стиль, сохранять **и синхронизировать шапку с реальными блоками** (§12.22).

---

## 5. Данные: диск ↔ контейнер

```
<disk>/mikrobill/            →  /mikrobill-data          (единственный mount)
├── entrypoint.sh            оркестратор, качается с RAW main при установке
├── entrypoint.log           лог старта (tee)
├── wp.log                   лог WP-модуля в UTF-8 (читать cat, не через /log роутера)
├── acme-cmd.txt             подсказка: строка acme с SAN для вставки в GUI ядра
├── secrets/                 db_password, admin_password, wp_db_password, wp_admin_password (600)
├── mysql/                   →  /var/lib/mysql           (bind)
├── data/                    →  /var/MikroBILL           (bind, целиком!)
│   ├── MikroBILL.xml        конфиг ядра (Linux-версия игнорирует /confdir=)
│   ├── bin/MikroBILL.dll    ядро + bin/web
│   ├── mb_channel           установленный канал: stable|beta
│   └── cert/                сертификаты ядра (его собственный каталог)
├── web/                     →  /var/www/html            (bind)
│   ├── .well-known/acme-challenge/   webroot HTTP-01 (создаёт 05)
│   ├── web.ver              маркер «web-файлы уже скопированы»
│   ├── payin/ actionin/ news/ tvin/   (chmod a=rwx — так требует установщик)
│   └── wp/                  WordPress: код + .wp_bundle_hash + .wp_state
├── acme/                    →  /root/.acme.sh           (bind: аккаунт, ключи, конфиги доменов, сам acme.sh)
├── cert/                    →  /etc/apache2/cert        (bind: mikrobill.crt / .key / .chain)
├── apache/                  mb-wp.conf (наш сниппет), mb-wp.conf.bad (при провале configtest)
├── container/               root-dir (rootfs образа), создаёт RouterOS
└── modules/                 опционально: горячая копия ВСЕХ модулей 00–07 (§8)
```

В образе (не на диске): `/opt/mikrobill-installer` (распакованный stable), `/opt/mikrobill-beta.zip`,
`/opt/wp-installers` (+ `manifest.json`, `BUNDLE_HASH`), `/opt/mikrobill-modules`, `/usr/local/bin/wp`, `/usr/share/dotnet`.

**`/run` в RouterOS-контейнере — не tmpfs.** Флаги супервизора и pidfile в `/var/run` переживают stop/start (§12.17).
Всё, что лежит в rootfs вне bind-каталогов (в т.ч. `/etc/apache2/apache2.conf`, `https.conf`), при repull теряется.

Порты (`EXPOSE`): **80** web+ACME · **443** https · **7402** ядро/MikroREMOTE · **3306** MariaDB.
Порт 80 на роутере должен быть свободен от `www`: `/ip/service/set www disabled=yes`.

---

## 6. Маркеры состояния (что делает старт идемпотентным)

| Маркер | Если есть | Если нет |
|---|---|---|
| `/mikrobill-data/entrypoint.sh` | встроенный entrypoint делает `exec` в него | работает встроенный |
| `MB_ENTRYPOINT_EXTERNAL=1` / `MB_LOG_SET=1` | не входить повторно / не включать tee дважды | — |
| `/var/lib/mysql/mysql` | datadir не инициализируется | `mariadb-install-db` |
| `secrets/db_password`, `secrets/admin_password` | пароль читается из файла | генерируется (env имеет приоритет и перезаписывает файл) |
| `/var/MikroBILL/bin/MikroBILL.dll` | установка не нужна | `NEED_INSTALL=1` |
| `/var/MikroBILL/MikroBILL.xml` | установка не нужна | **`NEED_INSTALL=1` — удаление = переустановка** |
| `/var/MikroBILL/mb_channel` | канал зафиксирован; `MB_VERSION` влияет **только на свежую установку** | пишется после успешного install |
| `$WEB_DIR/web.ver` | web из `bin/web` не копируется | `cp -rT /var/MikroBILL/bin/web → $WEB_DIR` |
| `$WP_DIR/wp-config.php` **и** `wp core is-installed` | WP установлен → upgrade/поддержка | offline first install |
| `$WP_DATA/.wp_bundle_hash` vs `/opt/wp-installers/BUNDLE_HASH` | равны → апгрейда нет | различны → `wp_upgrade` |
| `$WP_DATA/.wp_state` | информация о прошлом режиме/домене/cert (только диагностика) | пишется каждый старт |
| `$MB_APACHE_CONF` | перезаписывается целиком каждый старт | создаётся |
| `IncludeOptional /mikrobill-data/apache/` в `apache2.conf` | не добавляется повторно | дописывается один раз |
| `/etc/apache2/cert/mikrobill.crt` + SAN покрывает `WP_DOMAIN` | WP на https, vhosts 443 | WP на http, 443-vhosts не создаются |
| `/var/run/mikrobill.{start,stop,restart,container-stop}`, `.pid` | управление супервизором через systemctl-shim | — |

---

## 7. Переменные окружения (полный список из кода)

### Основные

| Переменная | Default | Где читается |
|---|---|---|
| `MB_VERSION` | `stable` (`stable`/`beta`) | `00`, `06` — только при свежей установке |
| `DB_NAME` / `DB_USER` | `mikrobill` / `mikrobill` | `00`, `04`, `05` (префикс WP-БД), `06` |
| `DB_PASSWORD` | пусто → генерация | `03` → файл → `04`, `06` |
| `ADMIN_LOGIN` | `Admin` | `00`, `06` |
| `ADMIN_PASSWORD` | пусто → генерация | `03` → `06` |
| `CONTAINER_IP` | авто из `eth0` / `hostname -i` | `05` (база PORT-режима, сеть админки), `06` |
| `CONTAINER_MASK` | `24` | `05` — расчёт сети для `Require ip` |
| `WEB_URL` | `http://$CONTAINER_IP` | только `06`, **внутри install-ветки**; `05` его больше не использует |

### Пути

`00-common.sh`: `WEB_DIR=/var/www/html` · `SECRET_DIR=/mikrobill-data/secrets` · `INSTALL_DIR=/opt/mikrobill-installer` ·
`DATA_DIR=/mikrobill-data/data` · `MYSQL_DIR=/mikrobill-data/mysql` · `WEB_DATA_DIR=/mikrobill-data/web`

`02-bind-mounts.sh`: `ACME_DIR=/mikrobill-data/acme` · `CERT_DIR=/mikrobill-data/cert`

### WordPress и Apache (`05-web.sh`, всё под `ENABLE_WP=1`)

| Переменная | Default |
|---|---|
| `ENABLE_WP` | `0` — выключено; `1` включает |
| `WP_INSTALLERS` | `/opt/wp-installers`, fallback `/mikrobill-data/wp-installers` |
| `WP_DATA` / `WP_DIR` | `/mikrobill-data/web/wp` / `/var/www/html/wp` |
| `WP_DB_NAME` / `WP_DB_USER` | `${DB_NAME}_wp` / `${DB_USER}_wp` (валидация `^[A-Za-z0-9_]+$`) |
| `WP_DB_PASS` / `WP_ADMIN_PASS` | пусто → генерация в `secrets/wp_*_password` |
| `WP_ADMIN_USER` | `wpadmin` |
| `WP_ADMIN_EMAIL` | NAME: `admin@<домен без www.>`; PORT: `admin@example.com`; невалидный → `admin@example.com` + warn |
| `WP_TITLE` | `MikroBILL Site` |
| `WP_DOMAIN` | пусто → **PORT** (`*:8080`); задан → **NAME**; `www.` → apex-редирект |
| `WP_ALIAS` | пусто; задаёт `ServerAlias` в 80/443 vhosts |
| `WP_ADMIN_NETWORKS` | пусто; список сетей через запятую, добавляется к сети контейнера для `Require ip` |
| `MB_DOMAIN` | пусто; используется **только** в тексте подсказки `acme-cmd.txt` |
| `WP_SSL_DIR` | `/etc/apache2/cert` |
| `WP_SSL_CERT` / `WP_SSL_KEY` / `WP_SSL_CHAIN` | `${WP_SSL_DIR}/mikrobill.crt` / `.key` / `.chain` |
| `MB_APACHE_DIR` | `/mikrobill-data/apache` (сниппет `mb-wp.conf`) |
| `WP_LOG` | `/mikrobill-data/wp.log` |
| `ACME_HINT_FILE` | `/mikrobill-data/acme-cmd.txt` |

Внутренние (не env): `WP_MODE`, `WP_BASE_URL`, `WP_CERT`, `APEX`, `REQ_IP`, `MB_APACHE_CONF`, `WP_STATE`.

Состав бандла: `wordpress-ru_RU.zip` (с language pack), тема `kadence`, плагины `kadence-blocks`,
`fluentform`, `fluent-smtp`, `limit-login-attempts-reloaded`, `updraftplus`, mu-plugin `mikrobill-guard.php`.
Страницы: `home`, `tariffs`, `contacts`, `privacy`. Префикс таблиц `mbwp_<hex3>_`, `FS_METHOD=direct`,
соли генерируются `openssl rand -base64 48`, `WP_DEBUG=false`, память 256M/512M,
автообновления и `DISALLOW_FILE_EDIT` выключены. `wp-config.php` — `chmod 640`.

### Служебные
`MB_MODULE_DIR` · `MB_ENTRYPOINT_EXTERNAL` · `MB_LOG_SET` · `RESTART_FLAG` · `STOP_FLAG` · `START_FLAG` · `CONTAINER_STOP_FLAG` · `PIDFILE`
(все флаги переопределяемы через env — дефолты в `00`, пути в `/var/run`).

### Генерируются конфигуратором, но **кодом не читаются**
`WP_LK_PREFIX`. Только legacy: `WP_ACME`.

---

## 8. CI/CD и релизы

### `auto-release.yml` — «Auto Release MikroBILL»
- Триггеры: `schedule: 0 3 * * *` (ежедневно 03:00 UTC) + `workflow_dispatch` с boolean `force`.
- Job `check-version`: качает `stable.zip` и `beta.zip` с mikro-bill.com; находит последний релиз `wp-bundle-*` (**нет → hard fail**) и тянет у него `manifest.json` → `bundle_hash` (валидация `^[0-9a-f]{12}$`).
- **Версия** = дата модификации `MikroBILL.dll|.exe` внутри `stable.zip` в формате **`DDMMYYYY`**; если бинарник не найден → `sha-<8 hex>`.
- Решение о сборке: `force` → да; тега нет на Docker Hub → да; иначе — да, только если в body последнего релиза `v*` другой `wp-bundle-<hash12>`.
- Артефакты между job: `stable-zip`, `beta-zip`, `wp-bundle-zip` (+ `sha256sum -c`).
- Job `build-and-push`: buildx, `platforms: linux/amd64`, push `<DOCKERHUB_USERNAME>/mikrobill-full:<version>` и `:latest`; GitHub Release `v<version>` с телом `**Tag:**`, `**SHA256:**`, `**WP bundle:**` и вложением `stable.zip`.
- Secrets: `DOCKERHUB_USERNAME`, `DOCKERHUB_TOKEN`.

> Строка `**WP bundle:** \`wp-bundle-<hash>\`` в body релиза — **функциональный маркер**. Формат ломать нельзя.

### `wp-bundle.yml` — «WP Bundle»
- Триггеры: `0 4 * * 1` (Пн 04:00 UTC) + `workflow_dispatch` `force`; `concurrency: wp-bundle`.
- Job `check-bundle`: версии core (`locale=ru_RU`) и 6 компонентов через API wordpress.org **без скачивания**.
- `bundle_hash` = sha256 канонической строки: `schema=1`, `core`, `core_locale=ru_RU`, `kadence`, `kadence-blocks`, `fluentform`, `fluent-smtp`, `limit-login-attempts-reloaded`, `updraftplus`, **`guard=<sha256 wp/mikrobill-guard.php>`** → 12-hex → тег `wp-bundle-<hash12>`.
- Если релиз с тегом уже содержит `wp-bundle.zip` — сборка пропускается (кроме `force`).
- Job `build-bundle`: кэш `downloads`, скачивание пинованных версий, проверка версии core и наличия `ru_RU.mo`/главных файлов плагинов, `staging/` + `manifest.json`, `zip -X`, `wp-bundle.zip.sha256`, публикация (`--clobber` при force).

### Порядок и следствия
`wp-bundle` (Пн 04:00) → ближайший `auto-release` (03:00) подхватывает новый hash → пересборка образа → при рестарте `05` видит другой `BUNDLE_HASH` → оффлайн-апгрейд WP.
**Правка `wp/mikrobill-guard.php` меняет bundle_hash** и через сутки приводит к пересборке и апгрейду WP.

### Как доставить правку модуля
1. **Штатно:** коммит в `main` → `auto-release` (по расписанию или `force`) → repull образа + повторный `setup.rsc`.
2. **Горячо, без пересборки:** скопировать **весь набор** `00–07` в `/mikrobill-data/modules/` и править там — entrypoint выбирает каталог целиком, отдельных файлов не подмешивает. Альтернатива — `MB_MODULE_DIR` с любым каталогом.
3. `entrypoint.sh` приезжает с RAW `main` при установке и **сам не обновляется**.

### Локальная сборка
`docker build .` **упадёт без файлов контекста**: нужны `stable.zip`, `beta.zip`, `wp-bundle.zip` в корне (их даёт CI; в git их нет).
`.gitignore` содержит только `stable.zip` — `beta.zip`/`wp-bundle.zip` не игнорируются, случайно не коммитить.
Внутри контейнера используется `mount --bind`, поэтому локальный запуск требует права на монтирование (`--cap-add SYS_ADMIN` / `--privileged`); автотестов нет.

---

## 9. `index.html` — контракт с роутером

Один файл, vanilla JS, ru/en (`I18N`), всё считается локально. Публикуется с `main` через GitHub Pages.

Константы: `DOCKER_IMAGE='registry-1.docker.io/efkot/mikrobill-full:latest'`,
`ENTRYPOINT_URL='https://raw.githubusercontent.com/<user>/<repo>/main/entrypoint.sh'`.

Поля → дефолты: `storage` (обязательный select), `folder=mikrobill`, `cname=mikrobill`, `usebridge=✓`, `bridge=bridge`,
`ip=192.168.88.10`, `mask=24`, `gw=192.168.88.1`, `nat=✓`, `whiteip=∅`, `boot=✓`, `mver=stable`, `dbpass/adminpass=∅`,
WP: `wpen`, `wpdomain`, `wplkprefix=lk|cabinet|kab|ab|custom`.

Функции: `cfg()`, `validate()`, `updateUi()`, `render()`, `buildSetup()`, `buildUninst()`, `buildDiag()`,
`buildBootstrap()`, `publishGist()`, `deleteGist()`, `copyText()`, `download()`, `crlf()`, `rsc()`.
**Экспорт всегда CRLF**, скрипты только ASCII, результат в `:log`.

`setup.rsc`: preflight (часы ≥2024, DNS, пакет container, диск, ≥1 GB / ≥2 GB с WP, bridge) → папка → write-probe →
`/tool/fetch` свежего `entrypoint.sh` → veth (+bridge port или routed-режим с masquerade) → mounts → envs →
`/container/add ... shm-size=256.0MiB logging=yes entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh` → start →
один dstnat-rule на белый IP (80,443,3306,7402) с comment `mb-<name>-nat`.

Env, которые реально пишет генератор: `DB_NAME`, `DB_USER`, `MB_VERSION`, опционально `DB_PASSWORD`, `ADMIN_PASSWORD`;
при WP — `ENABLE_WP=1`, `CONTAINER_IP`, `CONTAINER_MASK`, `WP_DOMAIN=www.<домен>`, `WP_LK_PREFIX`, `MB_DOMAIN=<префикс>.<домен>`.

`uninstall.rsc`: stop → delay 10s → remove контейнера, envs, mounts, **своих** NAT по comment `mb-<name>`, address/bridge port/veth, папки `container`. **Данные сохраняет**.
`check.rsc`: только чтение + `/disk/test direction=read`.
Gist: приватный gist от bot-аккаунта, токен обфусцирован в клиенте (XOR); bootstrap регистрирует `mikrobill-setup/uninstall/check`.

**Отставание генератора от кода (TODO):** нет полей `WP_ADMIN_NETWORKS` и `WP_ADMIN_EMAIL`, нет подсказки про SAN/acme.
Пока они задаются вручную через `/container/envs`. Без `WP_ADMIN_NETWORKS` админка WP доступна **только из сети контейнера**.

---

## 10. Куда класть новое + рецепты

| Задача | Куда |
|---|---|
| шаг старта контейнера | новый `modules/NN-*.sh` + правка массива `MODULES` в `entrypoint.sh` (см. предупреждение) |
| общие пути/функции | `modules/00-common.sh` |
| новые bind-каталоги | `modules/02-bind-mounts.sh` |
| логика БД / гранты | `modules/04-mariadb.sh` (WP-БД — в `05`) |
| Apache / WordPress / SSL-vhosts | `modules/05-web.sh` (**не** `wp-setup.sh`) |
| установка/каналы MikroBILL | `modules/06-mikrobill-install.sh` |
| поведение процесса, сигналы, флаги | `modules/07-mikrobill-supervisor.sh` + shim в `01` |
| пакеты, версии PHP/.NET/WP-CLI | `Dockerfile` |
| состав WP-бандла | `.github/workflows/wp-bundle.yml` (+ `05-web.sh` синхронно) |
| поля формы / RouterOS-скрипты | `index.html` (`cfg`, `validate`, `buildSetup`, `I18N` **ru и en**) |
| права в WP-админке | `wp/mikrobill-guard.php` |

**⚠ Добавление/переименование модуля — ломающая операция.** Список зашит в `entrypoint.sh`, который лежит на диске
и обновляется только при новой установке. Новый диск-оркестратор со старым образом даст `FATAL: module not found`.
Режим реакции по §16 — **repull + повторный `setup.rsc`**, а не слой совместимости.

**Рецепты**

*Новая env-переменная:* дефолт в `00-common.sh` (или `${VAR:-}` у потребителя) → использование в модуле →
поле + `buildSetup` + `I18N`(ru/en) в `index.html`, если задаётся пользователем → таблица §7.
Проверка: первый старт, рестарт с данными **и stop→start контейнера**.

*Правка `entrypoint.sh`:* сохранить `set -u`, оба guard-флага, порядок поиска модулей, `source`-семантику, финальный `exit 1`;
файл должен работать со старыми модулями (приезжает без пересборки образа).

*Правка `05-web.sh`:* ошибки WP не роняют контейнер; сохранять `.wp_bundle_hash`, оффлайн-принцип,
один сниппет + одну строку `IncludeOptional`, глобальный hardening, форму `0.0.0.0:443`,
**не писать `Listen 443`**, не запускать acme, не трогать `https.conf`/`admin.conf`/`ports.conf` ядра.

*Правка `07`:* флаги и pidfile сбрасываются на старте (в RouterOS `/run` персистентен); trap остаётся мягким.

*Смена версии компонента WP:* только через `wp-bundle.yml`; ручные теги не создавать.

*Правка `index.html`:* ru **и** en, CRLF и ASCII в `.rsc`, не сломать `mb-<name>`-тегирование NAT.

---

## 11. Правила для LLM

**MUST**
1. Прочитать §0-файлы и целевой модуль **до** предложений; сказать, что прочитано.
2. Ссылаться только на реальные пути/функции из кода.
3. Минимальные диффы; сохранять стиль «Блоки 01…NN», русские комментарии, `set -u`, `${VAR:-}`; шапку блоков держать в sync.
4. Сохранять идемпотентность (§6) и мягкое поведение WP-модуля.
5. Помнить: `entrypoint.sh` — с диска (RAW main), модули — из образа или горячего каталога (§8).
6. При изменении env/портов/путей/маркеров/состава бандла — обновить §5/§6/§7/§8 и этот файл.
7. Не хватает данных → до 3 конкретных вопросов, не додумывать.
8. К каждому изменению — способ проверки (§13).
9. Проверять три сценария: **первый старт**, **рестарт с данными**, **stop → start контейнера** (последний ловит персистентные флаги).

**MUST NOT**
1. Не менять схему тегов, формат `**WP bundle:**`, имена образов и `bundle_hash`-строку без явного запроса.
2. Не редактировать `wp-setup.sh` как «актуальный» код и не возвращать его в `Dockerfile`.
3. Не добавлять сетевые скачивания в рантайм WP (оффлайн из образа).
4. Не трогать `MikroBILL.xml`, `bin/`, `mysql/`, `secrets/` в коде деструктивно; не предлагать `rm` данных.
5. Не хардкодить пароли/токены, не логировать секреты, не «расшифровывать» gist-токен в ответах.
6. Не открывать 3306 наружу и не ослаблять гранты/`REVOKE FILE`.
7. Не менять порядок модулей и не переносить `WEB_URL`/IP-логику «по-тихому» (§12.3).
8. Не считать README истиной при расхождении с кодом.
9. **Не писать код миграции и обратной совместимости со старых релизов** (§16).
10. Не запускать acme из обвязки, не писать `Listen 443`, не править `https.conf`/`admin.conf`/`ports.conf` — это зона ядра (§17).

---

## 12. Известные расхождения и грабли (проверено по коду и на живом роутере)

1. **`WP_LK_PREFIX`** генерируется, но не читается. **`MB_DOMAIN`** читается только как текст подсказки `acme-cmd.txt` — домен ЛК реально задаётся в GUI ядра. **`CONTAINER_MASK`** теперь читается (`05`, сеть админки).
2. **`wp-setup.sh` — legacy**, логика перенесена в `05` (режимы PORT/NAME, hardening, `Require ip`, соли, `core is-installed`, `configtest`+`graceful`). В `Dockerfile` его `COPY` закомментирован. Владелец удалит файл из репо сам; до удаления не считать его источником истины.
3. **Порядок модулей:** `05` идёт **до** `06`. Новый `05` больше не зависит от `WEB_URL` (сам считает IP и base), но `06` по-прежнему вычисляет `WEB_URL` только внутри install-ветки. Перестановку не делать без запроса.
4. **acme.sh ставит ядро**, а не `Dockerfile`. `cron` в образе есть, но модулями не запускается; продление планирует ядро (acme.sh умеет ARI). Каталог `/root/.acme.sh` теперь bind на диск.
5. **README неполон:** не описаны `ENABLE_WP`, `WP_*`, модульная структура, маркеры, SSL-схема. Актуальный справочник — §7 и §17.
6. **`MB_VERSION` — только для свежей установки**; переключение stable↔beta на живых данных лишь пишет `NOTE`.
7. **Удаление `MikroBILL.xml` = триггер переустановки**, как и отсутствие `bin/MikroBILL.dll`. Repair-ветка для beta **удаляет `$INSTALL_DIR`** целиком.
8. **Два источника оркестратора:** образ и RAW `main`; установленный роутер не получает обновлений `entrypoint.sh` сам.
9. **Версия = дата бинарника `DDMMYYYY`.** Две сборки в один день дают один тег; `force` перезаписывает тег и `latest`.
10. **`auto-release` зависит от `wp-bundle`:** без релиза `wp-bundle-*` job падает — это ожидаемо.
11. **`sql_escape` экранирует только одинарные кавычки.** `04` вставляет имена БД без backticks и без валидации; `05` валидирует `^[A-Za-z0-9_]+$` и использует backticks. Пользовательский ввод не считать безопасным.
12. **Права/сеть по умолчанию щедрые:** NAT публикует **3306**; `root@127.0.0.1` с пустым паролем; `payin/actionin/news/tvin` — `a=rwx`. Ужесточение — только по запросу.
13. **Gist-токен лежит в клиенте** (XOR) — считать публичным; scope только `gist`.
14. **Только amd64.**
15. **Нет тестов/линтера.** Ориентир — shellcheck, CI его не гоняет.
16. **SSL/SAN.** Сертификат выпускает **ядро**: `/root/.acme.sh`, webroot `/var/www/html`, файлы `/etc/apache2/cert/mikrobill.{crt,key,chain}`, свой `https.conf` с `Listen 443` и `<VirtualHost 0.0.0.0:443>` (`ServerName` = домен ЛК). Обвязка acme не запускает и не продлевает. Пока в GUI нет параметра ACME, **SAN добавляется только вручную** (§17). Подхват — при старте контейнера. HTTP-01 для `www`/apex приходит в наш WP-vhost → `Alias` на webroot ядра и исключение из редиректа обязательны.
17. **Флаги супервизора персистентны.** В RouterOS `/run` не tmpfs: trap при остановке пишет `/var/run/mikrobill.container-stop`, файл доживает до следующего старта, и `07` сразу печатает `Container stop flag set, exiting entrypoint` → контейнер гаснет. **Фикс (ещё не в коде):** в блоке 01 `rm -f "$CONTAINER_STOP_FLAG" "$STOP_FLAG" "$START_FLAG" "$RESTART_FLAG"` + удаление мёртвого `$PIDFILE`. Временный обход — удалить файлы флагов в `<disk>/mikrobill/container/run/` через Files роутера или переопределить пути флагов через env.
18. **`HOME` не задан в `/container/shell`.** acme.sh берёт `$HOME/.acme.sh` → уходит в `/.acme.sh`, **регистрирует новый аккаунт** и кладёт серт мимо диска и мимо продления ядра. Всегда `--home /root/.acme.sh` (или `export HOME=/root`).
19. **Дубликат `Listen` роняет Apache на bind, и `configtest` это не ловит.** `05` не пишет `Listen 443` вообще; `mb_listen_count()` только предупреждает в комментариях сниппета. `Listen 8080` пишется, только если активного нет.
20. **`WP_DIR` лежит внутри `WEB_DIR`**, поэтому путь `/wp/wp-login.php` через дефолтный vhost ядра обходил бы `Require ip`. Поэтому hardening и ограничения — **в глобальном scope** с матчем `^/(wp/)?...`.
21. **`Require ip` по умолчанию = сеть контейнера** (`CONTAINER_IP/CONTAINER_MASK`). Без `WP_ADMIN_NETWORKS` админка WP из LAN даст 403 — это задуманное legacy-поведение, а не баг.
22. **Устаревшие шапки блоков:** в `02` и `03` комментарии всё ещё перечисляют удалённые миграционные блоки. Поправить при следующей правке этих файлов.
23. **`wp_set_urls` не понижает работающий https**, если сертификата нет. После потери SAN (§17) WP останется на https с неподходящим сертом до перевыпуска — осознанный выбор, чтобы не ломать рабочий сайт.
24. **Новые bind `cert`/`acme` перекрывают rootfs пустыми каталогами.** При первом переходе на эту схему оператор **вручную** копирует содержимое на диск (миграционного кода нет, §16), иначе ядро пойдёт перевыпускать сертификат.

---

## 13. Отладка

На роутере:
```
/log print follow where topics~"container"
/container/print detail
/container/shell [find where name=mikrobill]
/system/script/run mikrobill-check
/container/envs/print where list=mikrobill
```

Старт и модули (внутри контейнера):
```bash
tail -n 200 /mikrobill-data/entrypoint.log
grep -E 'Loading module|FATAL' /mikrobill-data/entrypoint.log | tail -20
mount | grep -E 'mysql|html|MikroBILL|acme|cert'      # ждём 5 bind
ls -l /mikrobill-data/secrets/                        # 4 файла, 600
mysql -uroot -e "show databases;"                     # mikrobill, mikrobill_wp
cat /var/MikroBILL/mb_channel
systemctl status mikrobill; echo $?                   # shim: 0=жив, 3=не жив
cat /var/run/mikrobill.pid
```

WordPress и Apache:
```bash
tail -n 80 /mikrobill-data/wp.log                     # mode=, base=, cert=, admin-net=
cat /mikrobill-data/apache/mb-wp.conf                 # наш сниппет (или .bad при провале)
grep -n IncludeOptional /etc/apache2/apache2.conf
grep -RnE '^[[:space:]]*Listen' /etc/apache2          # 443 ровно один раз
apachectl -S
cat /opt/wp-installers/BUNDLE_HASH; cat /mikrobill-data/web/wp/.wp_bundle_hash
wp --allow-root --path=/var/www/html/wp option get siteurl
```

Сертификат:
```bash
ls -l /mikrobill-data/cert /mikrobill-data/acme
openssl x509 -in /etc/apache2/cert/mikrobill.crt -noout -subject -ext subjectAltName -dates
echo | openssl s_client -connect 127.0.0.1:443 -servername www.<домен> 2>/dev/null | openssl x509 -noout -ext subjectAltName
grep -E 'Le_Domain|Le_Alt|Le_RealCertPath|Le_ReloadCmd' /root/.acme.sh/<домен>_ecc/<домен>.conf
```

Снаружи (с белого IP):
```bash
curl -I http://<apex>/            # 301 -> https://www
curl -I https://www.<домен>/      # 200
curl -I https://lk.<домен>/       # 200
curl -I http://<белый IP>/wp/wp-login.php   # 403 — обход закрыт
```

**Обязательный сценарий stop → start** (ловит §12.17):
```
/container/stop [find where name=mikrobill]; :delay 10s; /container/start [find where name=mikrobill]
```
Если контейнер сразу гаснет — смотреть флаги:
```
/file/print where name~"mikrobill/container/run/mikrobill"
/file/remove [find where name~"mikrobill/container/run/mikrobill."]
```

Логи: старт — `entrypoint.log`; WP — `wp.log` (и те же строки в `entrypoint.log`); Apache — `/var/log/apache2/mb-*-error.log` + стандартные Debian; БД — `mysqld_safe --skip-syslog`.

Типовые причины падения старта: не смонтирован `/mikrobill-data` (WARNING) · нет каталога модулей или `00-common.sh` (`FATAL`) ·
нет `MikroBILL.dll` после install (`FATAL`) · unset-переменная при `set -u` · **персистентный `container-stop` флаг** ·
отсутствует `https.conf`/`admin.conf` при plain `Include` в `apache2.conf` · дубликат `Listen`.

---

## 14. Безопасность

Секреты — только в `/mikrobill-data/secrets/*` (600) и в env контейнера; в коде/логах их быть не должно.
Пароль из env **перезаписывает** файл при каждом старте — ротация через env, а не правкой файла.
Не открывать 3306 без filter-правила. Не менять `REVOKE FILE`.

WP-уровни:
- **Apache (наш сниппет, глобально):** `xmlrpc.php` deny; `wp-config.php`/`.htaccess`/`.user.ini` deny; `php_admin_flag engine off` в `wp-content/uploads` и `wp-includes`; `Require ip` на `wp-login.php` и `wp-admin/*` (кроме `admin-ajax.php`/`admin-post.php`) для обоих вариантов пути (`/…` и `/wp/…`).
- **mu-plugin `mikrobill-guard.php`:** запрет `update_*`/`install_*`/`delete_*`/`edit_files`, роль `administrator` не выдаётся и не редактируется, `siteurl`/`home` защищены `pre_update_option_*`. **WP-CLI обходит guard** — так работают оффлайн-установка, апгрейд и смена адреса.
- `wp-config.php` — 640, файлы 644, каталоги 755, владелец `www-data`.

⚠ `Require ip` считается из `CONTAINER_IP/CONTAINER_MASK`; без `WP_ADMIN_NETWORKS` оператор из LAN получит 403. Это не баг — добавь свою сеть в env.

---

## 15. Актуальность

Файл — часть кода. PR, меняющий структуру, env, модули, порты, пути, маркеры или CI, **обязан** обновить соответствующий раздел.

Составлено по `main` @ `2904959` (2026-11-30). Ветка `add-beta` — историческая, за истину не брать.

**Статус внедрения на этот коммит:**

| Что | Состояние |
|---|---|
| `02`: bind `acme`/`cert`, миграции удалены | ✅ в коде |
| `03`: миграция секретов удалена | ✅ в коде |
| `05`: новая версия (PORT/NAME, SSL-потребитель, сниппет, hardening) | ✅ в коде, проверено на живом роутере |
| `07`: сброс персистентных флагов | ❌ **не в коде** (§12.17) |
| Шапки блоков `02`/`03` | ❌ устарели (§12.22) |
| `index.html`: `WP_ADMIN_NETWORKS`, `WP_ADMIN_EMAIL`, подсказка SAN | ❌ не сделано (§9) |
| Удаление `wp-setup.sh` | ⏳ делает владелец |
| Параметр строки ACME в GUI ядра | ⏳ ждём разработчика MikroBILL |

---

## 16. Политика совместимости: миграций нет (с 2026-11-28)

- Репозиторий не публичный, пользователь один. Обновление = **repull образа / повторный `setup.rsc`**, а не миграция данных.
- **Код миграции со старых релизов не пишем**: переносы каталогов/БД/маркеров, чтение legacy-форматов, автоконвертация конфигов — запрещены.
- Ломающие изменения (пути, имена БД, список модулей, формат маркеров) допустимы **без слоёв совместимости**; в описании релиза указывать «требуется repull + повторный `setup.rsc`».
- Разовые переносы данных делает **оператор вручную** (например, копирование `cert`/`acme` на диск перед первым старом схемы с новыми bind).
- **Контрольная точка «проверить позже»** (перед публичным релизом / появлением внешних пользователей): (1) версионный перекос диск-оркестратор ↔ модули (§8/§10); (2) нужна ли миграция путей/БД/маркеров; (3) автообновление `entrypoint.sh` на диске. До этого — не усложнять.

---

## 17. SSL/SAN: ручной сценарий (пока в GUI ядра нет параметра ACME)

**Роли.** Ядро выпускает и продлевает сертификат своей командой вида
`/root/.acme.sh/acme.sh --force --issue -d <домен ЛК> --webroot /var/www/html --log --server https://acme-v02.api.letsencrypt.org/directory`,
ставит файлы в `/etc/apache2/cert/mikrobill.{crt,key,chain}` и пишет `https.conf`. Обвязка только читает.

**Зачем SAN.** Один серт должен покрыть домен ЛК + `www` + apex, иначе WP на https получит неподходящий сертификат.
`05` пишет подсказку в `/mikrobill-data/acme-cmd.txt`.

**Порядок ручного выпуска (проверено 2026-11-29):**

1. DNS: A-записи для **всех** имён на белый IP (`@` не покрывает поддомены — `lk` нужна отдельная запись).
2. Предпроверка HTTP-01 **до** обращения к CA (не жжёт лимиты):
   ```bash
   mkdir -p /var/www/html/.well-known/acme-challenge
   echo san-ok > /var/www/html/.well-known/acme-challenge/san-test
   ```
   снаружи на каждое имя: `curl -s --resolve "<имя>:80:<белый IP>" http://<имя>/.well-known/acme-challenge/san-test` → `san-ok`, не 301.
3. Домен ЛК в GUI ядра = CN будущего серта (первый `-d`), чтобы продление ядром не сломало ЛК.
4. Выпуск и установка — **обязательно с `--home`**:
   ```bash
   /root/.acme.sh/acme.sh --home /root/.acme.sh --force --issue \
     -d lk.<домен> -d <домен> -d www.<домен> \
     --webroot /var/www/html --log \
     --server https://acme-v02.api.letsencrypt.org/directory

   /root/.acme.sh/acme.sh --home /root/.acme.sh --install-cert -d lk.<домен> --ecc \
     --key-file  /etc/apache2/cert/mikrobill.key \
     --cert-file /etc/apache2/cert/mikrobill.crt \
     --ca-file   /etc/apache2/cert/mikrobill.chain \
     --reloadcmd "apachectl graceful"
   ```
   `--ecc` нужен, потому что дефолт acme.sh — `ec-256`, каталог `<домен>_ecc`. Копировать файлы руками нельзя: `--install-cert` запоминает пути и обновляет их при продлении.
5. Проверить `Le_Alt` (должны быть два дополнительных имени) и SAN, затем **рестарт контейнера** — `05` поднимет WP на https.

**Грабли и лимиты:**
- Без `--home` acme уйдёт в `/.acme.sh` и создаст второй аккаунт (§12.18).
- Продление ядром своей одиночной командой **сотрёт SAN**; `acme.sh --cron` берёт имена из `Le_Alt` и сохранит. Дата продления видна в логе выпуска (`Next renewal time picked from ARI window`) — поставить напоминание и повторить выпуск.
- Let's Encrypt **не шлёт писем об истечении** (сервис отключён 04.06.2025) — контроль срока только свой.
- Лимиты: 5 сертификатов на **точный набор имён** за 7 дней (глобально по аккаунтам), 50 на registered domain за 7 дней (тоже глобально; для бесплатного DDNS bucket может быть общим с чужими пользователями), 5 неудачных валидаций на имя в час. Отладка — `--staging`. Отзыв серта лимиты не сбрасывает.
- Откат: выпуск с одним `-d <домен ЛК>` и тот же `--install-cert`.
