# AGENTS.md — MikroBILL full: контекст проекта для LLM

> **Читать первым в каждом новом чате.** Что за проект, где что лежит, как собирается/стартует,
> релизы, куда класть код, что не ломать.
> Репо: https://github.com/efkot-dev/mikrobill-full · ветка `main` · конфигуратор: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Источник истины и порядок чтения

Приоритет: **код > AGENTS.md > README.md**. README описывает идею и может отставать (§12).

Читать до правок (raw, ветка `main`)
Карта файлов: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`
Нет сети → попросить пользователя вставить содержимое, **не угадывать**.

---

## 1. TL;DR

**MikroBILL** (сторонний биллинг для MikroTik, сайт mikro-bill.com) упакован в **один Docker-образ**,
работающий **внутри MikroTik RouterOS 7** (`/container`, не Docker Engine). Это репо — не сам биллинг,
а **обвязка**: образ + оркестратор старта + генератор RouterOS-скриптов + авто-релизы.

- Внутри образа: Ubuntu 24.04, MariaDB, Apache 2.4 + PHP 8.4, .NET 6, WP-CLI, acme.sh, бинарь MikroBILL.
- Бинарь MikroBILL проприетарный, тянется с `https://mikro-bill.com/downloads/{stable,beta}`; **не в git**.
- Единственная точка монтирования: **`/mikrobill-data`** (папка на диске роутера).
- Старт **модульный**: `entrypoint.sh` (оркестратор) + `modules/00..07` (шаги).
  - Оркестратор лежит **на диске роутера** (качается с RAW `main` при установке), правится без пересборки.
  - Модули **ТОЛЬКО в образе** `/opt/mikrobill-modules`. **Дискового/env override нет** (убран 2026-12-03). Обновление модулей = новый образ (repull).
- Опциональный (`ENABLE_WP=1`) сайт-визитка WordPress, полностью **оффлайн** из WP-bundle в образе.
- **Домены только из env** (`MB_DOMAIN`/`MB_LK_PREFIX`). Файла `domains.conf` нет, чтения SAN серта нет (убрано 2026-12-03).
- Релизы: ежедневный GitHub Actions → Docker Hub `efkot/mikrobill-full:<DDMMYYYY>` + `latest`.
- Архитектура: **только `linux/amd64`** → x86 роутер или CHR. ARM не поддерживается.
- Тестов/линтера/CI-прогонов контейнера нет. Проверка — ручной запуск (пользователь печёт свежий образ).

---

## 2. Карта репо

```
/
├── AGENTS.md                  # этот файл (не в образе: .dockerignore *.md)
├── README.md                  # пользовательская дока (может отставать)
├── Dockerfile                 # сборка образа
├── entrypoint.sh              # ОРКЕСТРАТОР: только грузит модули (каталог из образа)
├── modules/                   # ШАГИ СТАРТА, копируются в /opt/mikrobill-modules
│   ├── 00-common.sh           #   пути, env-дефолты, is_mounted/bind_dir/sql_escape, автодетект сети
│   ├── 01-system-shims.sh     #   фейковые systemctl/busctl/dbus-send (без systemd)
│   ├── 02-bind-mounts.sh      #   bind mysql/web/data (НЕ модули)
│   ├── 03-secrets.sh          #   пароли DB/admin → secrets/
│   ├── 04-mariadb.sh          #   init datadir, mysqld_safe, grants, auto-repair
│   ├── 05-web.sh              #   Apache + ACME (env-mode) + опциональный WordPress
│   ├── 06-mikrobill-install.sh#   silent install / repair; WEB_URL из env/MB_DOMAIN/IP
│   └── 07-mikrobill-supervisor.sh # бесконечный цикл супервизора
├── index.html                 # КОНФИГУРАТОР (GitHub Pages), vanilla JS, ru/en
├── wp/mikrobill-guard.php     # mu-plugin: ограничения WP-админки
└── .github/workflows/         # auto-release.yml (ежедневно), wp-bundle.yml (пн)
```

Ветки: `main`, `add-beta` (историческая). Теги: `v<DDMMYYYY>`, `wp-bundle-<hash12>`.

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
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (супервизор = PID 1)
```

`ENTRYPOINT ["/entrypoint.sh"]` в образе на роутере **не используется** — RouterOS переопределяет.
Встроенная копия нужна для `docker run` и как fallback; её блок 01 передаёт управление внешней копии на диске.

---

## 4. Entrypoint и модули

### `entrypoint.sh` (только это)
1. Если есть `/mikrobill-data/entrypoint.sh` и `MB_ENTRYPOINT_EXTERNAL != 1` → `exec bash` в него (защита от рекурсии). **Остаётся** — путь итерации оркестратора.
2. `set -u` — **`set -e` намеренно НЕ используется**, ошибки обрабатываются вручную.
3. Однократно (`MB_LOG_SET`) лог: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. **`MODULE_DIR="/opt/mikrobill-modules"` (только образ).** Нет каталога → `FATAL exit 1`. Никаких `MB_MODULE_DIR`/`/mikrobill-data/modules`/`SCRIPT_DIR/modules`.
5. `source 00-common.sh` (нет → `FATAL`).
6. Последовательно `source` модули из **хардкод-массива** `01…07`. Нет любого → `FATAL exit 1`.
7. Если управление вернулось → `exit 1` (нормально не бывает: 07 — бесконечный цикл).

### Модули
| Модуль | Делает |
|---|---|
| `00-common` | пути/env-дефолты, функции, автодетект IP/mask по первому global IPv4 |
| `01-system-shims` | stub systemctl/busctl/dbus-send; `apache/httpd`→`apachectl`, `mikrobill`→флаги |
| `02-bind-mounts` | bind `mysql→/var/lib/mysql`, `web→/var/www/html`, `data→/var/MikroBILL`. **Модули не биндит** |
| `03-secrets` | пароли env→файл, иначе генерация (`openssl rand -hex 16/12`, chmod 600) |
| `04-mariadb` | init datadir, `mysqld_safe &`, wait ≤60s, grants, `mysqlcheck --auto-repair`; `REVOKE FILE` |
| `05-web` | Apache всегда стартует; ACME env-mode; домены из env; оффлайн WP. **Не роняет контейнер** |
| `06-install` | детект установки, stable/beta, `dotnet … /SILENT_INSTALL=<json>`, web-файлы, права |
| `07-supervisor` | `trap TERM/INT`; цикл start/wait/restart 5s; флаги stop/start/restart |

**Правила shell (критично):**
- Модули **`source`-ятся**, не исполняются. `exit` в модуле = смерть entrypoint. Мягкий выход: `return 0 2>/dev/null || exit 0`.
- Из-за `set -u` любой unset убивает старт → **всегда `${VAR:-}`**.
- Каждый модуль самодостаточен и идемпотентен; рестарт не стирает данные.
- Стиль «Блоки 01…NN», русские комментарии — сохранять.
- **05 держит все тела WP-функций inline.** Не урезать (§12).

---

## 5. Данные: диск ↔ контейнер

```
<disk>/mikrobill/ → /mikrobill-data (единственный mount)
├── entrypoint.sh      оркестратор, качается с RAW main при установке
├── entrypoint.log     лог старта (tee)
├── secrets/           db_password, admin_password, wp_db_password, wp_admin_password (600)
├── mysql/             → /var/lib/mysql (bind)
├── data/              → /var/MikroBILL (bind целиком): MikroBILL.xml, bin/, mb_channel, cert/
├── web/               → /var/www/html (bind): web.ver, payin/actionin/news/tvin, wp/
└── container/         root-dir (rootfs образа)
```

** Модули — только образ. Домены — только env.
В образе: `/opt/mikrobill-installer`, `/opt/mikrobill-beta.zip`, `/opt/wp-installers` (+`BUNDLE_HASH`),
`/opt/mikrobill-modules`, `/root/.acme.sh`, `/usr/local/bin/wp`, `/usr/share/dotnet`.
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
| `secrets/wp_*_password` | WP-пароли из файла | генерация при первой установке WP |
| `/var/MikroBILL/bin/MikroBILL.dll` | установка не нужна | `NEED_INSTALL=1` |
| `/var/MikroBILL/MikroBILL.xml` | установка не нужна | **`NEED_INSTALL=1` — удаление = переустановка** |
| `mb_channel` | канал фиксирован; `MB_VERSION` только для fresh install | пишется после установки |
| `$WEB_DIR/web.ver` | web не копируется | `cp -rT bin/web → $WEB_DIR` |
| `$WP_DIR/wp-config.php` | WP стоит → upgrade/maintenance | оффлайн first install |
| `.wp_bundle_hash` vs `BUNDLE_HASH` | равно → без upgrade | разные → `wp_upgrade` |

---

## 7. Конфигурация (домены только из env)

### Домены (05-web.sh) — два режима
- **env** (`MB_DOMAIN` задан, `ENABLE_WP!=0`): `LK=MB_LK_PREFIX.MB_DOMAIN`, `WP=www.MB_DOMAIN`, `apex=MB_DOMAIN`.
  ACME/https.conf/cron ведёт обвязка. **GUI биллинга = «HTTPS на внешнем хостинге»** (иначе два владельца серта конфликтуют).
- **none** (`MB_DOMAIN` пуст): только base-web ядра, WP не обслуживается.
- `domains.conf` и legacy-чтение SAN серта **удалены**. Смена домена на живой установке = **правка env контейнера + рестарт** (на совести пользователя).

### Секреты
DB/admin: env→файл, иначе генерация. WP: так же в `secrets/wp_*_password`.
**WP-админ логин `wpadmin`** (`WP_ADMIN_USER`), пароль `secrets/wp_admin_password`.

### Env
| Var | Потребитель | Примечание |
|---|---|---|
| `MB_VERSION` | 06 | stable/beta, только fresh install |
| `DB_PASSWORD`/`ADMIN_PASSWORD` | 03 | опционально, перекрывают secrets |
| `DB_NAME`/`DB_USER` | 00/04/05/06 | дефолт `mikrobill` |
| `ADMIN_LOGIN` | 06 | GUI-админ биллинга, дефолт `Admin` |
| `ENABLE_WP` | 05 | 1=on, 0=kill-switch (ранний выход). Генератор пишет всегда явно |
| `CONTAINER_IP`/`CONTAINER_MASK` | 00/05/06 | override; иначе автодетект |
| `WEB_URL` | 06 | явный web_url ядра; перекрывает fallback MB_DOMAIN/IP |
| `MB_DOMAIN` | 05 (домены) + 06 (WEB_URL fallback) | **двойной потребитель** (§12) |
| `MB_LK_PREFIX` | 05 | дефолт `lk`; `www` зарезервирован |
| `WP_ADMIN_USER`/`WP_ADMIN_PASS`/`WP_DB_PASS` | 05 | override; иначе secrets |
| `WP_ADMIN_NETWORKS` | 05 | доп. CIDR для wp-admin |

### Владение HTTPS
env-mode → GUI «внешний хостинг», серт ведёт контейнер. WP-выкл+домен → GUI ACME, серт ведёт ядро.
**Установщик не может пресетить режим** (в `INSTALL_JSON` нет поля https) — клик в GUI ручной, генератор печатает инструкцию.

### Сценарии (нумерация README)
1. Только ЛК, без WP — домен = адрес ЛК, ядро делает ACME через GUI.
2. Апгрейд: добавить WP позже — DNS 3 имён → GUI «внешний хостинг» → правка env (`ENABLE_WP=1`,`MB_DOMAIN`,`MB_LK_PREFIX`,`WEB_URL`) → рестарт. ЛК переезжает на `P.X`.
3. Сразу ЛК+WP — генератор пишет env, GUI «внешний хостинг», установка; серт + WP в том же старте.

---

## 8. CI/CD и релизы

- **auto-release.yml**: ежедневно 03:00 UTC + `workflow_dispatch force`. Версия = дата `MikroBILL.dll` в `stable.zip` как `DDMMYYYY` (нет бинаря → `sha-<8hex>`). Сборка: force / тега нет в Docker Hub / сменился `wp-bundle-<hash12>` в теле последнего `v*`-релиза. Пуш `<user>/mikrobill-full:<version>` + `:latest`; Release `v<version>` с `**Tag:**`, `**SHA256:**`, `**WP bundle:**` + `stable.zip`.
  > Строка `**WP bundle:** \`wp-bundle-<hash>\`` — **функциональный маркер** сравнения bundle. Формат не ломать.
- **wp-bundle.yml**: пн 04:00 UTC + force; `bundle_hash` = sha256 канонической строки версий core+6 компонентов → 12-hex → тег `wp-bundle-<hash12>`. Есть zip в релизе → skip (кроме force).
- Порядок: wp-bundle (пн) → ближайший auto-release подхватывает hash → rebuild → 05 видит иной `BUNDLE_HASH` → оффлайн WP upgrade. **Правка `wp/mikrobill-guard.php` меняет hash** → rebuild + upgrade у всех за сутки.
- Локальная сборка требует `stable.zip`,`beta.zip`,`wp-bundle.zip` в корне (CI даёт, не в git). `mount --bind` → нужен `--cap-add SYS_ADMIN`/`--privileged`. Автотестов нет.

---

## 9. index.html — контракт с роутером

Один файл, vanilla JS, ru/en (`I18N`), всё локально. Pages из `main`. Карта блоков 01–20 (для замены целыми блоками).
Константы: `DOCKER_IMAGE='registry-1.docker.io/efkot/mikrobill-full:latest'`, `ENTRYPOINT_URL=RAW main/entrypoint.sh`.
Поля: storage/folder/cname, usebridge/bridge, ip/mask/gw, nat/whiteip/boot, mver, dbpass/adminpass,
WP: `wpen`, `wpdomain`, `wplkprefix=lk|cabinet|kab|ab|custom`. **Экспорт всегда CRLF**, скрипты ASCII (без кириллицы), результат в `:log`.

`setup.rsc`: preflight (часы≥2024, DNS, container-пакет, диск, место ≥1GB/≥2GB с WP, bridge) → папка → write-probe →
`/tool/fetch` entrypoint.sh → veth → mounts → **envs** → `/container/add … cmd=/mikrobill-data/entrypoint.sh` → start → dstnat `mb-<name>-nat`.

**Env пишутся всегда (env-only):** `MB_VERSION`, опц. `DB_PASSWORD`/`ADMIN_PASSWORD`, **`ENABLE_WP` (0/1 всегда)**;
при домене — `MB_DOMAIN`; при WP — `MB_LK_PREFIX` + `WEB_URL=https://P.X`.

**DoH DNS-гейт (BLOCK 20, жёсткий):** `dnsA` (Google + Cloudflare fallback, тип A), `dnsNames` (1 имя без WP / 3 с WP),
`dnsVerified` по ключу имена+whiteIP. `render()` и `publishGist()` **не выдают setup-код/gist**, пока имена не резолвятся
(и не совпадают с белым IP, если задан). Кнопка «Проверить DNS». `isLkPrefix` отвергает `www`.

`uninstall.rsc`: stop→delay→remove container/envs/mounts/свой NAT по `mb-<name>`/address/veth/папку container. **Данные сохраняются**; wipe — комментарий, вручную.
`check.rsc`: read-only + `/disk/test direction=read`. Gist: приватный, токен XOR в клиенте (считать публичным, scope gist).

---

## 10. Куда класть новое + рецепты

| Задача | Где |
|---|---|
| шаг старта | новый `modules/NN-*.sh` + массив `MODULES` в entrypoint (⚠ ниже) |
| общие пути/функции | `00-common.sh` |
| БД/grants | `04-mariadb.sh` |
| Apache/ACME/WordPress | `05-web.sh` |
| установка/каналы | `06-mikrobill-install.sh` |
| процессы/сигналы | `07-supervisor.sh` + shim в 01 |
| пакеты/версии PHP/.NET/WP-CLI/acme | `Dockerfile` |
| состав WP-bundle | `wp-bundle.yml` (+ 05 синхронно) |
| поля/скрипты роутера | `index.html` (`cfg`,`validate`,`buildSetup`,`I18N` ru **и** en) |
| права WP-админки | `wp/mikrobill-guard.php` |

**⚠ Добавление/переименование модуля = breaking change.** Массив хардкод в entrypoint, который лежит **на диске установленных роутеров** и обновляется только при повторном `setup.rsc`. Новый модуль не запустится на старых роутерах; новый оркестратор со старым образом → `FATAL: module not found`. Нужно явное решение о совместимости.

**Рецепты:** новая env → дефолт в 00 (или `${VAR:-}`) → потребитель → поле+`buildSetup`+`I18N`(ru/en) → §7 → README. Проверка: чистый старт **и** рестарт с данными.
Правка entrypoint: сохранить `set -u`, оба guard-флага, `source`-семантику, финальный `exit 1`; **модули всегда из образа, не возвращать fallback**.
Правка 05: WP-ошибки не роняют контейнер; маркер `.wp_bundle_hash`; оффлайн; **тела WP-функций inline**; домены только из env.
Правка index: ru **и** en, CRLF/ASCII в `.rsc`, не ломать NAT-тег `mb-<name>`.

---

## 11. Правила для LLM

**MUST:** читать §0-файлы и целевой модуль до предложений; ссылаться только на реальные пути/функции; минимальные диффы, стиль «Блоки», русские комментарии, `set -u`, `${VAR:-}`; беречь идемпотентность (§6) и мягкое поведение WP; помнить entrypoint с диска (RAW main), модули только из образа; при смене env/портов/путей/bundle — обновлять §5/§7/§8 и этот файл; мало данных → до 3 конкретных вопросов, не угадывать; для каждой правки — метод проверки (§13), «первый старт» и «рестарт»; без миграций (§16).

**MUST NOT:** менять схему тегов/формат `**WP bundle:**`/имена образов/`bundle_hash`; сетевые загрузки в WP-runtime; деструктивно трогать `MikroBILL.xml`/`bin/`/`mysql/`/`secrets/`, предлагать `rm` данных; хардкодить пароли/токены, логировать секреты, «расшифровывать» gist-токен; ослаблять grants/`REVOKE FILE`; тихо менять порядок модулей или логику `WEB_URL`/IP; считать README истиной при конфликте с кодом; **возвращать дисковый/env override модулей**; **возвращать `domains.conf`/legacy-чтение SAN**; заменять тела WP-функций заглушками; пресетить GUI HTTPS из обвязки.

---

## 12. Грабли (проверено в коде)

1. `CONTAINER_IP`/`MASK` читаются 05/06, но и автодетектятся в 00. Env — только override.
2. `wp-setup.sh` — legacy (COPY закомментирован). Дефолты `operator`/PORT 8080/`/var/www/site`/БД `wordpress` — не актуальны. Кандидат на удаление.
3. Порядок: 05 **до** 06; `WEB_URL` считается в 06 только в ветке установки. Не переставлять без обсуждения.
4. **acme.sh ЕСТЬ в образе** (`/root/.acme.sh`), используется 05 env-mode. Старое утверждение «нет в Dockerfile» устарело — выпуск проверен 2026-12-03.
5. README неполон (не все `WP_*`, модули, маркеры). Актуальный env — §7.
6. `MB_VERSION` только fresh install; смена stable↔beta на живых данных ничего не меняет (канал в `mb_channel`).
7. Удаление `MikroBILL.xml` = триггер переустановки. Repair-ветка beta **удаляет `$INSTALL_DIR`** целиком.
8. Два источника оркестратора: образ и RAW main. Установленный роутер не получает обновления entrypoint автоматически — только повторный `setup.rsc`. Repull сам по себе не обновляет дисковый entrypoint.
9. Версия = дата бинаря `DDMMYYYY`; две сборки за день = один тег; force перезаписывает тег и latest.
10. auto-release зависит от wp-bundle: без хотя бы одного `wp-bundle-*` релиза job падает — это нормально.
11. `sql_escape` экранирует только одинарные кавычки; имена БД без backticks в 04. Не считать пользовательский ввод безопасным.
12. Дефолты permissive: NAT публикует 3306; `root@127.0.0.1` без пароля; `payin/…` `a=rwx`. Ужесточать только по запросу.
13. Gist-токен в клиенте (XOR) — считать публичным, scope gist. Реальных токенов в код не добавлять.
14. Только amd64; `check.rsc` печатает архитектуру.
15. Тестов/линтера нет; shellcheck-директивы есть, CI не гоняет.
16. Cron-guard в 05 (`pidof cron` + `crontab -l | grep acme.sh`) — только env-mode.
17. **Дисковый override модулей УБРАН (2026-12-03).** entrypoint блок 04 = фикс `/opt/mikrobill-modules`. Причина: старые модули на диске перекрывали свежий образ после repull → рассинхрон.
18. **Домены только из env (2026-12-03).** `domains.conf`, маркер автогенерации и legacy-чтение SAN удалены. 05 блок 03 строит `LK/WP/apex` из `MB_DOMAIN`/`MB_LK_PREFIX`. Смена домена = правка env + рестарт.
19. **История потери функций 05:** `703a0fe` заменил тела заглушкой → `command not found`; восстановлено `694bd44` из `e2463e4`. `wp_create_menu`: поиск через `term list nav_menu --name=Main` (не `menu list --name`) + guard `core is-installed`.
20. **Регуляры валидации домена/префикса в 05 должны сохранять квадратные скобки** — при вставке через web-редактор они однажды потерялись (`1ce6bd5`), блок стал нерабочим. Проверять после коммита.
21. **`MB_DOMAIN` — двойной потребитель:** 05 (домены) и 06 (`WEB_URL` fallback `http://MB_DOMAIN`). При WP генератор обязан писать `WEB_URL=https://P.X`, иначе ядро получит голый домен, а ЛК живёт на `P.X`.
22. **HTTPS нельзя пресетить установщиком** (нет поля в JSON) — ручной клик GUI.
23. WP-креды: `wpadmin` / `secrets/wp_admin_password`. GUI биллинга отдельно: `Admin` / `secrets/admin_password`.

---

## 13. Отладка

На роутере: `/log print follow where topics~"container"` · `/container/print detail` · `/container/shell [find where name=mikrobill]` · `/system/script/run mikrobill-check`.
В контейнере:
```
tail -n 200 /mikrobill-data/entrypoint.log
ls /opt/mikrobill-modules                 # модули ВСЕГДА здесь (образ)
cat /var/MikroBILL/mb_channel
mysql -uroot -e "show databases;"
curl -I http://127.0.0.1/
systemctl status mikrobill                # shim: 0=alive, 3=dead
cat /opt/wp-installers/BUNDLE_HASH; cat /mikrobill-data/web/wp/.wp_bundle_hash
cat /mikrobill-data/secrets/wp_admin_password   # пароль WP (логин wpadmin)
openssl x509 -in /etc/apache2/cert/mikrobill.crt -noout -ext subjectAltName
apachectl -S
```
Типичные падения: `/mikrobill-data` не смонтирован · нет `/opt/mikrobill-modules`/`00-common.sh` (битый образ) · нет `MikroBILL.dll` после установки · unset при `set -u`.
Рестарт: `/container/stop [find where name=mikrobill]; :delay 10s; /container/start [find where name=mikrobill]`.

---

## 14. Безопасность

Секреты только в `/mikrobill-data/secrets/*` (600) и env контейнера; не в коде/логах. Пароль из env перезаписывает файл при каждом старте (ротация через env). 3306 не открывать без filter. `REVOKE FILE` не менять.
WP-админка ограничена mu-plugin `mikrobill-guard.php` (запрет update/install/delete/edit_files, роль administrator не выдаётся, `siteurl`/`home` защищены; **WP-CLI обходит guard** — так работает оффлайн upgrade) + Apache `Require ip` на служебную сеть и `WP_ADMIN_NETWORKS`.

---

## 15. Актуальность

Файл — часть кода. PR, меняющий структуру/env/модули/порты/пути/маркеры/CI, **обязан** обновлять релевантный раздел.
Составлено из `main` @ 2026-12-03 (после коммитов: удаление fallback модулей, восстановление WP-функций `694bd44`, env-only домены в 05 и index). Ветка `add-beta` — историческая.

---

## 16. Политика совместимости: без миграций (с 2026-11-28)

Репо не публичное, пользователь один. Обновление = repull образа / повторный setup.rsc, не миграция данных.
Код миграций со старых релизов (перенос папок/БД/маркеров, чтение legacy-форматов, автоконвертация) — запрещён.
Breaking changes (пути, имена БД, список модулей, формат маркеров) допустимы без compat-слоёв; в описании релиза «requires repull + rerun setup.rsc».
Существующие migration-блоки — кандидаты на удаление, новые не добавлять.

**Открытые чекпойнты (до публичного релиза):**
1. Version skew дисковый-оркестратор ↔ модули образа (§10). Override модулей убран (§12.17) — один источник рассинхрона устранён; entrypoint-с-RAW vs модули-образа остаётся.
2. Нужны ли миграции путей/БД/маркеров.
3. Автообновление `entrypoint.sh` на диске (сейчас только повторный setup.rsc; repull не обновляет).
