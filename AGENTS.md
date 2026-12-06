# AGENTS.md — MikroBILL full: контекст проекта для LLM

> Что за проект, где что лежит, как собирается/стартует,
> релизы, куда класть код, что не ломать.
> Репо: https://github.com/efkot-dev/mikrobill-full · ветка `main` · конфигуратор: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Источник истины и порядок чтения

Приоритет: **код > AGENTS.md > README.md**. README описывает идею и может отставать (§12).

Читать до правок (raw, ветка `main`)
Карта файлов: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`
Нет сети → повторить инструмент жив, повторять до успеха, актуальность в чате может быть не точной с проектом работает несколько LLM, **не угадывать**.

---

## 1. TL;DR

**MikroBILL** (сторонний биллинг для MikroTik, сайт mikro-bill.com) упакован в **один Docker-образ**,
работающий **внутри MikroTik RouterOS 7** (`/container`, не Docker Engine). Это репо — не сам биллинг,
а **обвязка**: образ + оркестратор старта + генератор RouterOS-скриптов + ручные релизы обвязки.

- Внутри образа: Ubuntu 24.04, MariaDB, Apache 2.4 + PHP 8.4, .NET 6, WP-CLI, cron, модули старта.
  **Дистрибутивов в образе НЕТ** (онлайн-режим с 2026-12-05): образ ~200 МБ.
- Бинарь MikroBILL проприетарный, качается **при первом старте** с
  `https://mikro-bill.com/downloads/{stable,beta}` по env `MB_VERSION`; **не в git, не в образе**.
- WordPress (`ENABLE_WP=1`) ставится **из сети, самые свежие версии** с wordpress.org
  (core ru_RU + тема Kadence + 5 плагинов, список в 05). Обновления WP — **через админку WP**,
  обвязка версии не отслеживает и не обновляет. Bundle/hash-механизм удалён.
- **Первый старт требует интернет.** После установки рестарты работают без сети (маркеры §6).
  Все загрузки — в `/tmp`, после установки удаляются; кэша артефактов между рестартами нет.
- Единственная точка монтирования: **`/mikrobill-data`** (папка на диске роутера).
- Старт **модульный**: `entrypoint.sh` (оркестратор) + `modules/00..07` (шаги).
  - Оркестратор лежит **на диске роутера** (качается с RAW `main` при установке), правится без пересборки.
  - Модули **ТОЛЬКО в образе** `/opt/mikrobill-modules`.
    Обновление модулей = новый образ (repull).
- **Домены только из env** (`MB_DOMAIN`/`MB_LK_PREFIX`).
-- Релизы: **ручная сборка** (\workflow_dispatch`, semver обвязки `X.Y.Z`) → Docker Hub `<X.Y.Z>` + `<X.Y>` + `sha-<7>`; `latest` — только по флагу `promote_latest`. **Тег образа = версия обвязки; версия биллинга = env `MB_VERSION`** (в образ не входит, в релиз не пишется).`
- Архитектура: **только `linux/amd64`** → x86 роутер или CHR. ARM не поддерживается.
- CI: ручная сборка + smoke в Actions (\bash -n` модулей, наличие 00..07, php/dotnet/wp, паспорт сборки). Полного прогона контейнера нет; проверка на роутере — вручную.`.

---

## 2. Карта репо

```
/
├── AGENTS.md                  # этот файл (не в образе: .dockerignore allowlist)
├── README.md                  # пользовательская дока
├── Dockerfile                 # сборка образа (без дистрибутивов, apt-кэш/doc/man/locale вычищены)
├── .dockerignore              # allowlist: Dockerfile, .dockerignore, entrypoint.sh, modules/
├── entrypoint.sh              # ОРКЕСТРАТОР: только грузит модули (каталог из образа)
├── modules/                   # ШАГИ СТАРТА, копируются в /opt/mikrobill-modules
│   ├── 00-common.sh           #   пути, env-дефолты, is_mounted/bind_dir/sql_escape, автодетект сети, wait_for_network
│   ├── 01-system-shims.sh     #   фейковые systemctl/busctl/dbus-send (без systemd)
│   ├── 02-bind-mounts.sh      #   bind mysql/web/data (НЕ модули)
│   ├── 03-secrets.sh          #   пароли DB/admin → secrets/
│   ├── 04-mariadb.sh          #   init datadir, mysqld_safe, grants, auto-repair
│   ├── 05-web.sh              #   Apache + ACME (env-mode) + WP из сети (только first install)
│   ├── 06-mikrobill-install.sh#   скачивание дистрибутива + silent install / repair; WEB_URL из env/MB_DOMAIN/IP
│   └── 07-mikrobill-supervisor.sh # бесконечный цикл супервизора
├── index.html                 # КОНФИГУРАТОР (GitHub Pages), vanilla JS, ru/en; BLOCK 15 = setup с re-run guard
├── wp/mikrobill-guard.php     # LEGACY: mu-plugin больше НЕ устанавливается (кандидат на удаление)
└── .github/workflows/
    └── build.yml              # ручной dispatch: version X.Y.Z → build → Docker Hub + Release (без версии биллинга)
```

Ветки: main`, `add-beta` (историческая). Теги релизов: `v<X.Y.Z>` (версия обвязки)

---

## 3. Как работает на роутере

```
index.html (Pages, всё считается в браузере) → setup/uninstall/check.rsc (+ bootstrap через Gist)
   ↓ /import
RouterOS 7: veth → bridge (или routed) · /container/mounts src=<disk>/mikrobill dst=/mikrobill-data
   /container/envs (MB_VERSION, ENABLE_WP, MB_DOMAIN, MB_LK_PREFIX, WEB_URL, ...)
   /container/add remote-image=...:latest root-dir=<disk>/mikrobill/container
                  entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh   ← ВАЖНО
   dstnat белый IP 80,443,3306,7402 → IP контейнера
   ↓
bash /mikrobill-data/entrypoint.sh (копия с RAW main) → модули из /opt/mikrobill-modules (ОБРАЗ)
   → первый старт: сеть → скачивание MikroBILL (+ WP при ENABLE_WP=1) → установка
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (супервизор = PID 1)
```

`ENTRYPOINT ["/entrypoint.sh"]` в образе на роутере **не используется** — RouterOS переопределяет.
Встроенная копия нужна для `docker run` и как fallback; её блок 01 передаёт управление внешней копии на диске.

**setup.rsc содержит re-run guard (§9):** повторный запуск на живом/частично развернутом
окружении обрывается со списком артефактов ДО любых изменений (включая перезапись entrypoint.sh).

---

## 4. Entrypoint и модули

### `entrypoint.sh` (только это)
1. Если есть `/mikrobill-data/entrypoint.sh` и `MB_ENTRYPOINT_EXTERNAL != 1` → `exec bash` в него (защита от рекурсии).
2. `set -u` — **`set -e` намеренно НЕ используется**, ошибки обрабатываются вручную.
3. Однократно (`MB_LOG_SET`) лог: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. **`MODULE_DIR="/opt/mikrobill-modules"` (только образ).** Нет каталога → `FATAL exit 1`.
5. `source 00-common.sh` (нет → `FATAL`).
6. Последовательно `source` модули из **хардкод-массива** `01…07`. Нет любого → `FATAL exit 1`.
7. Если управление вернулось → `exit 1` (нормально не бывает: 07 — бесконечный цикл).

### Модули
| Модуль | Делает |
|---|---|
| `00-common` | пути/env-дефолты, функции, автодетект IP/mask, **wait_for_network** (§7b) |
| `01-system-shims` | stub systemctl/busctl/dbus-send; `apache/httpd`→`apachectl`, `mikrobill`→флаги |
| `02-bind-mounts` | bind `mysql→/var/lib/mysql`, `web→/var/www/html`, `data→/var/MikroBILL`. **Модули не биндит** |
| `03-secrets` | пароли env→файл, иначе генерация (`openssl rand -hex 16/12`, chmod 600) |
| `04-mariadb` | init datadir, `mysqld_safe &`, wait ≤60s, grants, `mysqlcheck --auto-repair`; `REVOKE FILE` |
| `05-web` | Apache всегда стартует; ACME env-mode; домены из env; **WP из сети только при first install** |
| `06-install` | детект установки; при NEED_INSTALL: wait_for_network → curl дистрибутива → unzip → silent install |
| `07-supervisor` | `trap TERM/INT`; цикл start/wait/restart 5s; флаги stop/start/restart |

**Правила shell (критично):**
- Модули **`source`-ятся**, не исполняются. `exit` в модуле = смерть entrypoint. Мягкий выход: `return 0 2>/dev/null || exit 0`.
- Из-за `set -u` любой unset убивает старт → **всегда `${VAR:-}`**.
- Каждый модуль самодостаточен и идемпотентен; рестарт не стирает данные и **не качает ничего заново**.
- Стиль «Блоки 01…NN», русские комментарии — сохранять.
- **05 держит все тела WP-функций inline.** меню ЛК идемпотентно, дубли удаляются при прогоне. Не урезать (§12).

---

## 5. Данные: диск ↔ контейнер

```
<disk>/mikrobill/ → /mikrobill-data (единственный mount)
├── entrypoint.sh      оркестратор, качается с RAW main при установке
├── entrypoint.log     лог старта (tee)
├── build-info.txt     паспорт сборки обвязки (из образа, перезапись при старте)
├── secrets/           db_password, admin_password, wp_db_password, wp_admin_password (600)
├── mysql/             → /var/lib/mysql (bind)
├── data/              → /var/MikroBILL (bind целиком): MikroBILL.xml, bin/, mb_channel, cert/
├── web/               → /var/www/html (bind): web.ver, payin/actionin/news/tvin, wp/
└── container/         root-dir (rootfs образа)
```

**Модули — только образ. Домены — только env. Дистрибутивов в образе нет.**
В образе: `/opt/mikrobill-modules`, `/usr/local/bin/wp` (WP-CLI 2.12.0, sha256-пин), `/usr/share/dotnet`.
`/opt/mikrobill-build-info` (паспорт: version/git_sha/build_date/версии компонентов) → при каждом старте копируется в `/mikrobill-data/build-info.txt` (читает check.rsc).`
Runtime-каталоги: `/opt/mikrobill-installer` (создаёт 06 при установке), `/root/.acme.sh`
(выпуск серта проверен 2026-12-05), `/etc/apache2/cert/` (рабочие серты).
`/opt/mikrobill-beta.zip`, `/opt/wp-installers`, `BUNDLE_HASH` — **больше не существуют**.
Порты: **80** web+ACME · **443** https · **7402** ядро/MikroREMOTE · **3306** MariaDB.
Порт 80 свободен от `www`: `/ip/service/set www disabled=yes`.

---

## 6. Маркеры идемпотентности

| Маркер | Есть | Нет |
|---|---|---|
| `/mikrobill-data/entrypoint.sh` | встроенный делает `exec` в него | встроенный работает |
| `MB_ENTRYPOINT_EXTERNAL=1`/`MB_LOG_SET=1` | не входить повторно / не включать tee дважды | — |
| `/var/lib/mysql/mysql` | datadir готов | `mariadb-install-db` |
| `secrets/db_password`,`admin_password` | пароль из файла | генерация (env приоритетнее, перезаписывает) |
| `secrets/wp_*_password` | WP
