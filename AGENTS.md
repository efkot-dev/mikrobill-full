# AGENTS.md — MikroBILL full: контекст проекта для LLM

> Что за проект, где что лежит, как собирается/стартует, релизы,
> куда класть код, что не ломать.
> Репо: https://github.com/efkot-dev/mikrobill-full · ветка `main`
> Конфигуратор: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Источник истины и порядок чтения

Приоритет: **код > AGENTS.md > README.md**. README описывает идею и может отставать.

Читать до правок (raw, ветка `main`):
- карта файлов: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`
- содержимое: `https://api.github.com/repos/efkot-dev/mikrobill-full/contents/<path>`
  (base64) или `https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/<path>`
- после каждого коммита — перечитать изменённое, не верить памяти.

С проектом работает несколько LLM: актуальность в чате может быть неточной, **не угадывать**.
Нет сети → повторить, инструмент жив; не выдумывать содержимое файлов.
Стиль: RU, кратко, LF, код целиком файлами; для больших чувствительных — точные блоки
«найди → замени» с якорями. Diff — только по запросу.

---

## 1. TL;DR

**MikroBILL** (сторонний биллинг для MikroTik, mikro-bill.com) упакован в **один Docker-образ**.
Репо — не сам биллинг, а **обвязка**: образ + оркестратор старта + генератор RouterOS-скриптов
+ deploy/undeploy для Debian VPS + ручные релизы обвязки.

Три канонических таргета:
- **RouterOS 7** (`/container`, не Docker Engine): veth/bridge, внешний entrypoint на диске.
- **Debian 13 VPS** (Docker Engine): `docker run --network host`, `deploy.sh`/`undeploy.sh`.
- **Debian 13 native** (без Docker, systemd): `deploy-native.sh`/`undeploy-native.sh`,
  модули 00/03/04/06/05 на хосте через `MB_NATIVE=1`, оркестратор `native-setup.sh` (§10b).

Генератор установки — `generate/` (GitHub Pages): автономный HTML, работает с диска,
три шага (таргет → параметры → код/файлы/Gist), генерирует `.rsc` и самодостаточный
`mb-setup.sh` (все параметры внутри, §15).

Внутри образа: Ubuntu 24.04, MariaDB 10.11, Apache 2.4 + PHP 8.4 (Sury), .NET 6 ASP.NET Core,
WP-CLI 2.12.0 (sha256-пин), cron, HEALTHCHECK (80+7402), модули старта.
**Дистрибутивов в образе НЕТ** (онлайн-режим с 2026-12-05): образ ~200 МБ.

- Бинарь MikroBILL проприетарный, качается **при первом старте** с
  `https://mikro-bill.com/downloads/{stable,beta}` по env `MB_VERSION`; не в git, не в образе.
  **Установщик MikroBILL сам ставит acme.sh** (`/root/.acme.sh`) — обвязка его не качает.
- WordPress (`ENABLE_WP=1`) ставится из сети, свежие версии: core ru_RU + тема Kadence +
  плагины (Kadence Blocks, Fluent Forms, FluentSMTP, Limit Login Attempts Reloaded,
  UpdraftPlus) + Cache Enabler (page-cache, ставит обвязка). Обновления WP — через админку.
- Первый старт требует интернет; после установки рестарты без сети (маркеры §6).
  Загрузки в `/tmp`, после установки удаляются; кэша артефактов между рестартами нет.
- Единственная точка монтирования: **`/mikrobill-data`**. Имя держать везде.
- Старт модульный: `entrypoint.sh` (оркестратор) + `modules/00..07`.
  Оркестратор на RouterOS лежит на диске (качается с RAW main), правится без пересборки;
  на VPS работает entrypoint из образа (внешнюю копию НЕ класть — она перебивает образную).
  Модули **ТОЛЬКО в образе** `/opt/mikrobill-modules`; обновление модулей = repull.
- Домены только из env (`MB_DOMAIN`/`MB_LK_PREFIX`).
- Локаль ядра: `MB_LOCALE` (дефолт `ru_RU.UTF-8`). Данные локалей (ru_RU/en_US) зашиты в
  образ (`locales` + `locale-gen`), выбор/экспорт — блок 08 `00-common` на каждом старте;
  .NET-ядро берёт культуру из `LANG` → `ru-RU` (§7c).
- Релизы: ручная сборка (`workflow_dispatch`, semver обвязки `X.Y.Z`) → Docker Hub
  `X.Y.Z` + `X.Y` + `sha-<7>`; `latest` только по флагу `promote_latest`.
  Тег образа = версия обвязки; версия биллинга = env `MB_VERSION`, в релиз не пишется.
- Архитектура: только `linux/amd64`. ARM не поддерживается.
- CI: ручная сборка + smoke (bash -n модулей, наличие 8 штук, php/exif, dotnet, wp,
  паспорт сборки). Полного прогона контейнера нет; проверка на устройстве — вручную.

---

## 2. Карта репо

```
/
├── AGENTS.md                  # этот файл (не в образе: .dockerignore allowlist)
├── README.md                  # пользовательская дока (RouterOS + VPS)
├── Dockerfile                 # сборка образа + HEALTHCHECK
├── .dockerignore              # allowlist: Dockerfile, .dockerignore, entrypoint.sh, modules/
├── .gitignore
├── entrypoint.sh              # ОРКЕСТРАТОР: только грузит модули (каталог из образа)
├── deploy.sh                  # VPS Debian 13: пакеты/daemon.json/run/nft/fail2ban/TZ/MB_LOCALE/ИТОГО
├── undeploy.sh                # VPS: удалить только проектное (--yes, --keep-data)
├── deploy-native.sh           # Debian 13 без Docker: пакеты/dotnet/wp-cli/binds+fstab/units/nft/fail2ban
├── undeploy-native.sh         # native: удалить только проектное (--yes, --keep-data)
├── native-setup.sh            # native-оркестратор: source 00,03,04,06,05 (без 01/02/07)
├── modules/                   # ШАГИ СТАРТА, копируются в /opt/mikrobill-modules
│   ├── 00-common.sh           #   пути, env-дефолты, is_mounted/bind_dir/sql_escape, автодетект сети, wait_for_network, локаль MB_LOCALE (блок 08)
│   ├── 01-system-shims.sh     #   фейковые systemctl/busctl/dbus-send (без systemd)
│   ├── 02-bind-mounts.sh      #   bind mysql/web/data/acme/cert (НЕ модули); уже смонтированное пропускает
│   ├── 03-secrets.sh          #   пароли DB/admin/WP → secrets/
│   ├── 04-mariadb.sh          #   init datadir, mysqld_safe, grants, auto-repair; REVOKE FILE
│   ├── 05-web.sh              #   Apache + ACME (env-mode) + WP из сети (только first install) + cron
│   ├── 06-mikrobill-install.sh#   скачивание дистрибутива + silent install / repair; WEB_URL из env
│   └── 07-mikrobill-supervisor.sh # супервизор PID1 + 02b: tail-проброс логов Apache на mount
├── generate/                  # КОНФИГУРАТОР (GitHub Pages), автономный, работает с диска
│   ├── index.html             #   3 шага: таргет → параметры → код/файлы/Gist; встроенные тела скриптов
│   ├── app.css
│   ├── app-common.js          #   i18n, состояние, пароли, DNS, gist, навигация
│   ├── app-ros.js             #   генераторы setup/uninstall/check.rsc (CRLF)
│   ├── app-debian.js          #   генерация mb-setup.sh (docker/native, меню живой установки)
│   └── check.js               #   CI-проверка: node --check, sync встроенных тел, bash -n
└── .github/workflows/
    ├── build.yml              # ручной dispatch: version X.Y.Z → build → Docker Hub + Release
    ├── static.yml             # публикация Pages (конфигуратор)
    └── generator-check.yml    # проверка генератора: node --check, sync тел, bash -n
```

Ветки: `main`, `add-beta` (историческая). Теги релизов: `v<X.Y.Z>` (версия обвязки).
`wp/mikrobill-guard.php` удалён (legacy mu-plugin больше не устанавливается).

---

## 3. Как работает на роутере

```
generate/index.html (Pages, всё считается в браузере) → setup/uninstall/check.rsc (+ bootstrap.rsc через Gist)
   ↓ /import
RouterOS 7: veth → bridge (или routed) · /container/mounts src=<disk>/mikrobill dst=/mikrobill-data
   /container/envs (MB_VERSION, ENABLE_WP, MB_DOMAIN, MB_LK_PREFIX, WEB_URL, ...)
   /container/add remote-image=efkot/mikrobill-full:latest root-dir=<disk>/mikrobill/container
                  entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh   ← ВАЖНО
   dstnat белый IP 80,443,3306,7402 → IP контейнера
   ↓
bash /mikrobill-data/entrypoint.sh (копия с RAW main) → модули из /opt/mikrobill-modules (ОБРАЗ)
   → первый старт: сеть → скачивание MikroBILL (+ WP при ENABLE_WP=1) → установка
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (супервизор = PID 1)
```

`ENTRYPOINT ["/entrypoint.sh"]` в образе на роутере **не используется** — RouterOS переопределяет.
Встроенная копия нужна для `docker run` (VPS) и как fallback; её блок 01 передаёт управление
внешней копии на диске. **На VPS внешнюю копию не класть** — иначе фиксы entrypoint из нового
образа не применятся (половина фикса).

setup.rsc содержит re-run guard (§9).

---

## 4. Entrypoint и модули

### `entrypoint.sh` (только это)
1. Если есть `/mikrobill-data/entrypoint.sh` и `MB_ENTRYPOINT_EXTERNAL != 1` → `exec bash` в него.
2. `set -u` — **`set -e` намеренно НЕ используется**, ошибки обрабатываются вручную.
3. Однократно (`MB_LOG_SET`) лог: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. `MODULE_DIR="/opt/mikrobill-modules"` (только образ). Нет каталога → FATAL exit 1.
5. `source 00-common.sh` (нет → FATAL).
6. Последовательно `source` модулей из хардкод-массива. Нет любого → FATAL exit 1.
7. Если управление вернулось → exit 1 (нормально не бывает: 07 — бесконечный цикл).

**Фактический порядок массива:** `01, 02, 03, 04, 06, 05, 07` — **06 (install) ДО 05 (web)**.
Это важно: установщик MikroBILL ставит acme.sh, и к моменту 05 он уже есть.

### Модули
| Модуль | Делает |
|---|---|
| `00-common` | пути/env-дефолты, функции, автодетект IP/mask, wait_for_network (§7b), чистка протухшего IPC, локаль MB_LOCALE (блок 08, §7c) |
| `01-system-shims` | stub systemctl/busctl/dbus-send; apache/httpd→apachectl, mikrobill→флаги |
| `02-bind-mounts` | bind mysql/web/data/acme/cert; **уже смонтированные цели пропускает** (VPS: 5×-v → bind не нужен, caps не нужны) |
| `03-secrets` | пароли env→файл, иначе генерация (openssl rand -hex, chmod 600) |
| `04-mariadb` | init datadir, mysqld_safe --skip-syslog &, wait ≤60s (mysqladmin ping), grants, mysqlcheck --auto-repair; REVOKE FILE; bind 0.0.0.0 |
| `05-web` | Apache всегда стартует (при ENABLE_WP=1); ACME env-mode; домены из env; WP из сети только при first install; cron (acme + wp-cron */15) |
| `06-install` | детект установки (MikroBILL.dll + MikroBILL.xml); при NEED_INSTALL: wait_for_network → curl дистрибутива → unzip → silent install; mb_channel |
| `07-supervisor` | trap TERM/INT; цикл start/wait/restart 5s; флаги stop/start/restart; **02b: tail -n 0 -F логов Apache → /mikrobill-data/logs/** |

Правила shell — §11.

---

## 5. Данные: диск ↔ контейнер

```
/mikrobill-data (единственный mount; RouterOS: <disk>/mikrobill, VPS: /mikrobill-data)
├── entrypoint.sh      оркестратор (только RouterOS, качается с RAW main)
├── entrypoint.log     лог старта (tee)
├── build-info.txt     паспорт сборки обвязки (из образа, перезапись при старте)
├── secrets/           db_password, admin_password, wp_db_password, wp_admin_password (600)
├── mysql/             → /var/lib/mysql (bind): datadir + error-log <hostname>.err
├── data/              → /var/MikroBILL (bind целиком): MikroBILL.xml, bin/, mb_channel, cert/
├── web/               → /var/www/html (bind): web.ver, payin/actionin/news/tvin, wp/
├── acme/              → /root/.acme.sh (состояние acme.sh, переживает repull)
├── cert/              → /etc/apache2/cert (рабочие серты)
├── apache/            сгенерированные vhost-конфиги (MB_APACHE_DIR)
├── logs/              apache-access.log, apache-error.log (VPS: проброс для fail2ban)
├── deploy.env         параметры деплоя (VPS: маркер идемпотентности, 600)
└── container/         root-dir (rootfs образа, только RouterOS)
```

Модули — только образ. Домены — только env. Дистрибутивов в образе нет.
В образе: `/opt/mikrobill-modules`, `/usr/local/bin/wp`, `/usr/share/dotnet`,
`/opt/mikrobill-build-info` (паспорт → копируется в build-info.txt при каждом старте).
Runtime: `/opt/mikrobill-installer` (создаёт 06), `/root/.acme.sh` (ставит установщик MikroBILL),
`/etc/apache2/cert/`. Порты: **80** web+ACME · **443** https · **7402** ядро/MikroREMOTE · **3306** MariaDB.
На RouterOS порт 80 свободен от www: `/ip/service/set www disabled=yes`.

MySQL error-log: `log_error` нигде не задан → mysqld_safe пишет в `datadir/<hostname>.err`
(на mount). `log_warnings` дефолт 2 → `Access denied` пишется без правок конфига.
Имя файла зависит от hostname (RouterOS: x86; VPS: hostname хоста) — glob `*.err`.

---

## 6. Маркеры идемпотентности

| Маркер | Есть | Нет |
|---|---|---|
| `/mikrobill-data/entrypoint.sh` | встроенный делает exec в него (RouterOS) | встроенный работает (VPS) |
| `MB_ENTRYPOINT_EXTERNAL=1` / `MB_LOG_SET=1` | не входить повторно / не включать tee дважды | — |
| `MB_LOG_TAILS=1` | не запускать tail-проброс дважды (07) | — |
| `/var/lib/mysql/mysql` | datadir готов | mariadb-install-db |
| `secrets/db_password`, `admin_password` | пароль из файла | генерация (env приоритетнее, перезаписывает) |
| `secrets/wp_*_password` | WP-пароли из файла | генерация |
| `data/mb_channel` | канал зафиксирован | пишется после успешного install |
| `bin/MikroBILL.dll` + `MikroBILL.xml` | установка есть | NEED_INSTALL=1 → скачивание + silent install |
| `web/wp/wp-config.php` + `wp core is-installed` | WP живёт, tune | wp_first_install из сети |
| `web/wp/.wp_tune_v1` | разовая чистка сделана | wp_migrate_v1 |
| `web/wp/.wp_state` | состояние WP-режима записано | пишется в 05 |
| `web/web.ver` | web-файлы скопированы | cp из bin/web |
| `acme/acme.sh` | acme.sh установлен (ставит установщик MikroBILL) | 05 пропустит выпуск |
| `deploy.env` (VPS) | повторный deploy без вопросов | интерактив (только tty) |

Рестарт не стирает данные и не качает ничего заново. Засевы gated маркерами: замена
скрипта НЕ перезапустит засев — удалить маркер/каталог, потом рестарт.

---

## 7. Сеть

- **RouterOS:** автодетект `ip -4 -o addr show scope global | head -1` → CONTAINER_IP/MASK;
  override env `CONTAINER_IP`/`CONTAINER_MASK`. `calc_service_net` → служебная сеть для
  `Require ip` wp-admin (+ `WP_ADMIN_NETWORKS`).
- **VPS (host-network):** `MB_HOST_NETWORK=1` (ставит deploy.sh). «Служебной сети» нет —
  авто-`Require ip` отключён (гейт в 05, блок 02); wp-admin открыт, если не задан
  `WP_ADMIN_NETWORKS`, неудачные входы прикрывает fail2ban. IP контейнера = IP хоста.
- TZ контейнера = TZ хоста (deploy.sh передаёт `-e TZ` с timedatectl). Иначе события
  «из будущего» и бан не работает.

### 7b. wait_for_network
12 попыток × 5s, любой HTTP-ответ (даже 4xx/5xx) = сеть есть. Используется в 06 перед
скачиванием дистрибутива. Не sleep-магия: readiness-ожидания (mysqladmin ping в 04,
wait_for_network в 06).

### 7c. Локаль (MB_LOCALE)
Данные локалей зашиты в образ (Dockerfile: `locales` + `locale-gen ru_RU.UTF-8 en_US.UTF-8`,
исходники i18n после генерации удалены). Блок 08 `00-common` на каждом старте читает
`MB_LOCALE` (дефолт `ru_RU.UTF-8`), сверяет с `locale -a`, экспортирует `LANG` и пинит
`LC_NUMERIC=C.UTF-8` (числа в shell/awk с точкой). `LC_ALL` намеренно не задаётся —
перебил бы пин. Неизвестная локаль → fallback `C.UTF-8` + WARN. .NET-ядро берёт культуру
из `LC_ALL`/`LC_MESSAGES`/`LANG` → `ru-RU` (ICU есть через php-intl): форматы дат/чисел
в НОВЫХ описаниях операций; уже записанные не меняются. Маркеры не нужны — export
идемпотентен каждый старт. TZ (§7) и локаль — разные вещи: TZ = часовой пояс хоста.

---

## 8. Релизы

- Только ручная сборка: `workflow_dispatch`, input `version` (semver `X.Y.Z`, валидация),
  `promote_latest` (boolean, default false).
- Неизменяемость: тег `X.Y.Z` уже есть на Hub → отказ; релиз `vX.Y.Z` уже есть → отказ.
- Теги: `X.Y.Z`, `X.Y` (minor), `sha-<7>`; `latest` только при `promote_latest=true`.
- build-args: VERSION/GIT_SHA/BUILD_DATE → паспорт `/opt/mikrobill-build-info`.
- Smoke: 8 модулей `.sh`, `bash -n` каждого + entrypoint, php exif, dotnet AspNetCore 6,
  wp --version, паспорт непустой. Полного прогона контейнера нет.
- GitHub Release `vX.Y.Z` с паспортом сборки. Версия биллинга в образ/релиз не входит.
- Образ: `efkot/mikrobill-full` (registry-1.docker.io). Актуальный релиз: v1.4.0 (2026-12-18).
- Цикл хотфикса: правка в репо → поднять VERSION → запечь образом (ручной workflow) →
  дождаться push → на устройстве скачать ОБНОВЛЁННЫЙ deploy.sh (VPS) / uninstall+setup
  (RouterOS). Образ несёт правки entrypoint/модулей, deploy-скрипт — правки хоста. Нужны ОБА.
  Native: образ не нужен — новый deploy-native.sh + повторный запуск (модули re-fetch с
  RAW main); версия native-обвязки = `NATIVE_VERSION` в deploy-native.sh.

---

## 9. Re-run guard и идемпотентность деплоя

- **setup.rsc (BLOCK 21 в generate/app-ros.js):** повторный запуск на живом/частично развернутом
  окружении обрывается со списком артефактов ДО любых изменений (включая перезапись
  entrypoint.sh). Переустановка: uninstall.rsc (данные сохраняются) → setup.rsc.
- **deploy.sh (VPS):** идемпотентен, повторный запуск безопасен и не задаёт вопросов.
  Приоритет параметров: env живого контейнера > `deploy.env` > интерактив (только tty;
  при `curl | bash` первый запуск откажется с внятной ошибкой). При смене образа — repull
  (rm + run с сохранёнными env), данные на mount живут. Маркер пишется после успешного run.
- **undeploy.sh:** удаляет только проектное (контейнер+образы, каталог данных, своя
  nft-таблица и include, свои jail/filter + reload, dangling prune). НЕ трогает системные
  пакеты/сервисы/swap/daemon.json/штатный фильтр mysqld-auth. Флаги `--yes`, `--keep-data`;
  без tty и без `--yes` данные оставляются. Молчалив к ошибкам (`|| true`).

---

## 10. VPS-развёртывание (Debian 13)

Канон: только `docker run --network host`, один путь, Compose не плодить.
`/etc/docker/daemon.json`: `{"iptables": false, "ip6tables": false}` (чужой мержить, не
перетирать). Пакеты: `docker.io nftables fail2ban ca-certificates` **без**
`--no-install-recommends` (docker CLI приходит рекомендацией).

- run: `--network host --restart unless-stopped --stop-timeout 60` (07 ждёт MariaDB до 40s),
  `--log-opt max-size=10m max-file=3`, mount `/mikrobill-data` + 5×-v
  (mysql/web/data/acme/cert) → 02 видит готовые mount и не делает bind, caps не нужны.
- HEALTHCHECK образа (curl 80 + /dev/tcp 7402, start-period 600s) исполняет Docker и
  RouterOS ≥7.22.
- **nftables:** точечная таблица `inet mikrobill`, **policy accept**, hook input priority 0.
  Rate-limit новых соединений: `iifname != "lo" tcp dport {80,443,7402,3306} ct state new
  meter mb_rl4 { ip saddr limit rate over 60/minute burst 20 packets } counter drop` (+ ip6).
  `over` обязателен (без него смысл инвертируется); `counter` для наблюдаемости; lo не
  лимитируем (локальные PHP→DB коннекты). Никаких своих policy drop и чужих ruleset не
  трогаем; в `/etc/nftables.conf` только дописать `include`, если файл есть.
  3306 публичный (MikroRemote с динамических IP) — защита rate-limit + fail2ban, не drop.
- **fail2ban:** два автономных jail в `jail.d/*.local`, **никогда не писать `[DEFAULT]`**.
  - `mikrobill`: filter=mikrobill (свой: `POST /(?:wp/)?wp-login\.php → 200`, успех=302),
    port=80,443, logpath=/mikrobill-data/logs/apache-access.log, 5/600/3600.
  - `mikrobill-mysql`: filter=mysqld-auth (штатный), port=3306,
    logpath=/mikrobill-data/mysql/*.err, 3/600/3600.
  - Оба: backend=polling, ignoreip=127.0.0.1/8 ::1, banaction=nftables-multiport[blocktype=drop].
  - logpath обязан существовать до старта jail (touch / ожидание .err ≤60s).
  - Экшн nftables живёт в `inet f2b-table`/`f2b-chain`, у каждого jail свой set; соседство
    безопасно. Сеты создаются по ПЕРВОМУ бану (on-demand) — отсутствие сета ≠ поломка.
  - datepattern своего фильтра экранируется `%%` (configparser-интерполяция fail2ban):
    `%%d/%%b/%%Y:%%H:%%M:%%S %%z`. Одиночный `%` роняет ВЕСЬ fail2ban-server при старте
    (все jail, включая чужие sshd/xrdp).
  - Перед reload — gate `fail2ban-client -t || die`: кривой фильтр валит деплой с понятной
    ошибкой, а не оставляет хост без банов.
  - После `systemctl restart` ждать `fail2ban-client ping` (асинхронный старт, сокет ~1s).
  - Админка биллинга неудачные входы НЕ логирует → jail её не покрывает (пароль + rate-limit).
    7402 в fail2ban не заводится.
- **Логи:** 07 (блок 02b) пробрасывает реальные файлы Apache tail'ами на mount:
  `*access.log → logs/apache-access.log`, `*error.log → logs/apache-error.log`
  (`tail -n 0 -F`, guard MB_LOG_TAILS). MySQL .err и так на mount. Имена файлов и
  datepattern сверять эмпирически; TZ хоста = TZ контейнера.
- **Cron внутри контейнера работает как на RouterOS** (acme-renewal + wp-cron */15) —
  осознанное отступление от «без cron» по решению владельца. На хосте скрипты cron/демонов
  не создают.
- Валидация обязательна (эмпирически): WP — неудачный вход → grep → fail2ban-regex
  (matched>0) → довесить до maxretry → status → unbanip. MySQL — с ВНЕШНЕГО IP (loopback
  в ignoreip) 3 неверных пароля → Access denied в .err → fail2ban-regex → status → unbanip.
- Бан вешается на IP: за CGNAT один адрес = много людей; само-локаут лечится с консоли.

---

## 10b. Native-развёртывание (Debian 13, без Docker)

Третий таргет: те же данные `/mikrobill-data`, те же модули, контейнерную специфику
заменяет systemd. Взаимоисключающий с Docker-таргетом на одном хосте (порты/данные):
deploy.sh отказывает при наличии `mikrobill.service`, deploy-native.sh — при живом
контейнере `mikrobill`.

- **Пакеты штатные trixie**: PHP 8.4 (Sury НЕ нужен), MariaDB 11.8 (в образе 10.11 —
  LTS, совместимость проверять эмпирически), apache2, cron, nftables, fail2ban.
  .NET 6 — тем же `dotnet-install.sh` (НЕ пакетами MS: у них зависимость libicu52–74,
  в trixie libicu76). WP-CLI — тот же sha256-пин. Локали ru_RU/en_US — `locale-gen`.
- **Модули на хосте** `/opt/mikrobill-modules` (образа нет), качаются с RAW main при
  каждом deploy-native.sh; обновление модулей = повторный deploy-native.sh.
  Оркестратор `native-setup.sh` → `/opt/mikrobill-native-setup.sh`: source `00,03,04,06,05`
  (порядок как в entrypoint: 06 ДО 05). НЕ используются: 01 (shims не нужны — настоящий
  systemd), 02 (binds делает deploy + fstab), 07 (супервизор заменяет юнит).
- `MB_NATIVE=1` гейты в модулях: 04 — конфиг drop-in `99-mikrobill.cnf` и init datadir
  делает deploy, демон владеет systemd, root локально через unix_socket (пустой
  root@127.0.0.1 НЕ создаётся); 05 — cron через `systemctl enable --now cron`.
  Остальные модули без правок. Smoke CI по-прежнему ждёт 8 модулей.
- **Данные**: те же bind `/mikrobill-data/{mysql,web,data,acme,cert}` → системные пути,
  но с записью в fstab (маркер `# mikrobill-native binds`) + drop-ins
  `RequiresMountsFor` для mariadb/apache2. Тюнинг PHP/Apache — только drop-in файлами
  (`99-mikrobill.ini`, `conf-available/mikrobill*.conf`), системные конфиги не sed-им
  (кроме штатных правок 05: IncludeOptional, Listen 443).
- **Юниты**: `mikrobill.service` = `dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER`,
  `Restart=always RestartSec=5 KillSignal=SIGTERM TimeoutStopSec=60` — семантика 07;
  `ConditionPathExists` на MikroBILL.dll; env `LANG/TZ` из `/etc/mikrobill/runtime.env`.
  GUI биллинга вызывает настоящий `systemctl restart/stop/start mikrobill` — попадает
  в наш юнит (явный stop systemd не перезапускает). `mikrobill-setup.service` — oneshot
  при каждой загрузке (ACME-retry, WP-tune, маркеры §6 те же), `Restart=on-failure`.
  Юниты пишутся ДО первого setup: установщик биллинга вызывает systemctl — должен
  попадать в наши юниты (поведение установщика под настоящим systemd — эмпирически).
- **fail2ban/nft**: таблица `inet mikrobill` и filter идентичны Docker-таргету;
  logpath нативные: web — `/var/log/apache2/*access.log` (проброс tail не нужен),
  mysql — `/mikrobill-data/mysql/*.err` (`log_error` в datadir задан drop-in).
  TZ = TZ хоста по определению. Валидация банов — как §10, эмпирически.
- **Маркер параметров**: `/mikrobill-data/native.env` (600, shell-формат %q, как
  deploy.env); повторный deploy без вопросов. Паспорт `/opt/mikrobill-build-info`
  (mode=native) генерирует deploy.
- **Миграция**: docker→native на тех же данных — ок (10.11→11.8, upgrade через
  debian-start); native→docker — НЕЛЬЗЯ (даунгрейд MariaDB не поддерживается).
- **Грабли native**: .NET 6 + libicu76 — probing до «версия сборки+30» покрывает 76,
  страховка `CLR_ICU_VERSION_OVERRIDE=76` в runtime.env; установщик может создать свой
  юнит — сверить `systemctl cat mikrobill` после install; bind поверх живого datadir —
  mariadb останавливать ДО bind (deploy это делает); apparmor-профиль mariadb (если
  enforced) с bind-datadir — проверить.

## 11. Правила shell (критично)

- Модули **source-ятся**, не исполняются. `exit` в модуле = смерть entrypoint.
  Мягкий выход: `return 0 2>/dev/null || exit 0`.
- Из-за `set -u` любой unset убивает старт → **всегда `${VAR:-}`**.
- Каждый модуль самодостаточен и идемпотентен; рестарт не стирает данные и не качает заново.
- Стиль «Блоки 01…NN», русские комментарии — сохранять.
- 05 держит все тела WP-функций inline; меню ЛК идемпотентно, дубли удаляются. Не урезать.
- sed правок конфигов — **только в нужной секции** диапазоном `/^\[Section\]/,/^\[/ s/.../.../`;
  глобальная замена ломает служебные секции.
- «Ключ в конфиге» ≠ «ключ поддерживается версией» — сверять с дефолтным конфигом.
- Source os-release/чужих env-файлов — **только в подоболочке**: их `NAME`/`VERSION`
  перетирают наши константы (грабля: NAME="Debian GNU/Linux" ломал docker run).
- Проверки в скриптах не роняют деплой до аудита (`|| true`); утилиты (ss/pgrep) могут
  отсутствовать — пустой вывод ≠ «нет листенера».
- В новых хостовых скриптах — никаких cron/демонов/watcher'ов; один entrypoint-супервизор.
  Cron внутри контейнера — осознанное исключение (§10), не плодить новое.
  Native-таргет (§10b) — второе осознанное исключение: systemd-юниты
  (mikrobill/mikrobill-setup) и системные apache2/mariadb/cron обязательны,
  cron-записи только через гейт `MB_NATIVE` в 05, своих watcher'ов не плодить.

---

## 12. Что не ломать

- Модули — только образ; оркестратор на диске — только RouterOS. На VPS внешнюю копию
  entrypoint не класть. Native (§10b): модули на хосте `/opt/mikrobill-modules` —
  единственное исключение, entrypoint.sh там не используется вообще.
- Native: не убирать гейты `MB_NATIVE` в 04/05; имена юнитов `mikrobill.service` /
  `mikrobill-setup.service` (на них завязан GUI биллинга); маркер fstab
  `# mikrobill-native binds`; взаимное исключение deploy.sh ↔ deploy-native.sh.
- Домены — только env; файла domains.conf нет.
- Каталог данных и все пути — `/mikrobill-data`, имя держать везде (скрипты, jail, README).
  БД/пути WordPress не менять.
- Миграции со старых релизов не писать до публичного релиза; несовместимое закрывается
  repull, данные на mount живут.
- Smoke CI ждёт ровно 8 модулей `.sh` — не добавлять/удалять без правки workflow.
- `.dockerignore` allowlist: deploy/undeploy/доки в образ не попадают — не ломать allowlist.
- generate/index.html: `.rsc` — CRLF, `.sh` — LF; gist-токен только scope `gist`; DNS-проверка
  обязательна (DoH; в офлайне — явный чекбокс «пропустить»). Встроенные тела скриптов должны
  совпадать с файлами репо — проверяет CI `generator-check`.
- Не трогать чужие nft-таблицы/ruleset, чужие jail (`[DEFAULT]` не писать), системные
  пакеты/сервисы/swap/daemon.json при откате.
- 05: тела WP-функций inline, меню идемпотентно — не урезать.
- При правках поведения — обновлять и README, и AGENTS.md.

---

## 13. Известные ограничения и грабли

- Только amd64; первый старт требует интернет; рестарты после установки — без сети.
- RAM: prefork 15 воркеров, PHP 256M — тюнинг под маломощные устройства.
- Канал фиксируется после установки (mb_channel); смена MB_VERSION на живой установке — no-op.
- WP обновляется через админку, биллинг — своими средствами; обвязка версии не отслеживает.
- acme.sh ставит установщик MikroBILL, не обвязка; при WP ядро в GUI = «HTTPS на внешнем
  хостинге», иначе конфликт двух владельцев сертификата.
- Реальные имена логов и datepattern — эмпирически; TZ хоста = TZ контейнера, иначе бан слепой.
- Внешний entrypoint на диске перебивает образный → фиксы entrypoint из нового образа не
  применятся, пока не обновить внешнюю копию (RouterOS) / не класть её (VPS).
- Старый deploy.sh + новый образ = половина фикса; обновлять оба.
- Бан по IP за CGNAT = collateral; само-локаут с консоли.
- `%` в конфигах fail2ban = `%%`: одиночный `%` в datepattern роняет весь fail2ban-server
  (все jail). Лечится экранированием; gate `-t` в deploy.sh (§10).
- fail2ban стартует асинхронно (ждать ping после restart); nft-сеты — по первому бану.
- MB_LOCALE: не задавать `LC_ALL` (перебьёт пин `LC_NUMERIC=C.UTF-8`); .NET читает `LANG`.
- README может отставать от кода (приоритет §0).

---

## 14. Политика совместимости

Никаких миграций со старых релизов. Несовместимое закрывается repull (pull + пересоздание
контейнера), данные на mount живут. Засевы/инициализация gated маркерами (§6): замена
скрипта не перезапустит засев — удалить маркер/каталог, потом рестарт и первое действие
пользователя. undeploy пригоден для «начать с чистого листа» без раздумий о миграциях.

---

## 15. Генератор установки (generate/)

- **Автономный HTML**: открывается с диска (`file://`), внешних запросов нет, кроме Gist по кнопке.
- **Три шага**: таргет (RouterOS 7 / Debian 13 + Docker / Debian 13 native) → параметры → результат.
- **RouterOS**: `buildSetup`/`buildUninst`/`buildDiag` в `app-ros.js` → `setup.rsc`/`uninstall.rsc`/
  `check.rsc`, экспорт CRLF.
- **Debian**: `app-debian.js` собирает самодостаточный `mb-setup.sh`: конфиг-блок (все параметры
  шага 2, пароли генерируются в браузере) + встроенные тела `deploy.sh`/`deploy-native.sh` и
  `undeploy.sh`/`undeploy-native.sh` (для меню). Скрипт пишет `deploy.env`/`native.env` до запуска
  тела, поэтому установка идёт без вопросов; при живой установке спрашивает «переустановить /
  удалить / повысить Docker → native» (native → Docker запрещён).
- **Gist**: ROS — 3 `.rsc` + `bootstrap.rsc` (PATCH); Debian — один `mb-setup.sh`. Токен только scope `gist`.
- **EOL**: `.rsc` — CRLF, `.sh` — LF; не смешивать.
- **Sync**: встроенные тела = файлы репо; `generate/check.js` в CI сверяет их побайтно.
- **Pages**: `static.yml` публикует `generate/` как корень; старый корневой `index.html` удалён.
