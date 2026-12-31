# MikroBILL в одном Docker-контейнере: MikroTik RouterOS 7 и Debian VPS

Внутри образа: MariaDB, Apache 2.4 + PHP 8.4, .NET 6, WP-CLI, cron, HEALTHCHECK.
**Дистрибутивов в образе нет** — образ лёгкий (~200 МБ), сам MikroBILL и WordPress
скачиваются из интернета **при первом старте**. После установки контейнер работает
без интернета: все данные лежат в одной папке `/mikrobill-data`.

Три канонических варианта развёртывания:
- **RouterOS 7** (`/container`): оркестратор старта — внешний `entrypoint.sh` на диске
  роутера (правится без пересборки образа), генератор `setup.rsc`/`uninstall.rsc`/`check.rsc`.
- **Debian 13 VPS** (Docker Engine): `docker run --network host`, скрипты `deploy.sh` /
  `undeploy.sh` (фаервол, fail2ban, TZ, health). Логика старта — entrypoint из образа.
- **Debian 13 native** (без Docker, systemd): `deploy-native.sh`/`undeploy-native.sh`,
  модули на хосте через `MB_NATIVE=1`.

Архитектура: только **x86/amd64** (x86-роутер, CHR или x86 VPS). ARM не поддерживается.

> **Первому старту нужен интернет:** `mikro-bill.com` (дистрибутив биллинга; его
> установщик заодно ставит acme.sh), `wordpress.org` (если включён WP). Загрузки идут
> с ретраями; при отсутствии сети установка подождёт и повторит попытку, а не сломается молча.

## Генератор установки (рекомендуется)

Автономный конфигуратор: **https://efkot-dev.github.io/mikrobill-full/** — работает с диска,
без сети (кроме публикации в Gist по кнопке). Три шага: таргет → параметры → результат.

- **RouterOS 7:** `setup.rsc`, `uninstall.rsc`, `check.rsc`; через Gist — ещё `bootstrap.rsc`,
  который одной командой скачивает и регистрирует скрипты в System → Scripts.
- **Debian 13:** самодостаточный `mb-setup.sh` со всеми параметрами внутри. При живой установке
  спрашивает: переустановить / удалить / повысить Docker → native (обратное понижение
  не поддерживается).

## Каналы: stable и beta

Образ один для обоих каналов, выбор — переменная `MB_VERSION`:
- `stable` (по умолчанию) — при первом старте скачивается последняя версия с
  `https://mikro-bill.com/downloads/stable`;
- `beta` — аналогично с `https://mikro-bill.com/downloads/beta`.

Версия всегда свежая на момент установки, отдельных манифестов нет. Канал фиксируется
после установки (файл `mb_channel`): смена `MB_VERSION` на уже работающем биллинге
ничего не меняет — канал применяется только к новой установке.

## WordPress-сайт (опционально, ENABLE_WP=1)

Сайт-визитка ставится **из сети, самыми свежими версиями** при первом старте:
WordPress (русская локаль), тема Kadence и плагины Kadence Blocks, Fluent Forms,
FluentSMTP, Limit Login Attempts Reloaded, UpdraftPlus; дополнительно обвязка ставит
Cache Enabler (page-cache).

- Скачанное используется один раз и удаляется — в образе и на диске архивы не хранятся.
- **Дальнейшие обновления — через админку WordPress**, как на обычном сайте.
  Обвязка версии не отслеживает и ничего не переустанавливает при рестартах.
- Доступ к wp-admin/wp-login:
  - **RouterOS:** Apache `Require ip` — служебная сеть контейнера + ваши сети через
    `WP_ADMIN_NETWORKS`;
  - **VPS (host-network):** служебной сети нет, авто-ограничение отключено
    (`MB_HOST_NETWORK=1`); доступ открыт, если не задан `WP_ADMIN_NETWORKS`,
    неудачные входы прикрывает fail2ban.
- `xmlrpc.php` закрыт в Apache глобально (`Require all denied`).
- Логин админа WP: `wpadmin`, пароль — в `secrets/wp_admin_password`.

## Конфигуратор и генератор скриптов (RouterOS)

**https://efkot-dev.github.io/mikrobill-full/** — заполните поля и получите готовые
`setup.rsc` / `uninstall.rsc` / `check.rsc` под ваш диск, IP, bridge, канал и пароли.
Экспорт копированием и файлом — всегда CRLF (RouterOS читает файлы как Windows-текст).

Для доменов обязательна кнопка **«Проверить DNS»**: все имена должны заранее
резолвиться в белый IP роутера, иначе код установки не выдаётся.

Доставка на роутер через приватный GitHub Gist: кнопка «Опубликовать в Gist» создаёт
gist от имени bot-аккаунта (токен со scope только `gist`) со всеми скриптами плюс
`bootstrap.rsc`; роутер скачивает их голым HTTPS-запросом (`/tool/fetch`) и регистрирует
в System -> Scripts. После успешной установки кнопка «Удалить Gist» убирает скрипты
с GitHub — пароли больше не хранятся на GitHub.

Все скрипты пишут результаты в системный журнал (`:log info` / `:log warning`),
поэтому отчёт виден и при запуске кнопкой "Run Script" в WinBox GUI, и в терминале.

## Установка на RouterOS

**Способ A — ручной import:**
1. Сгенерируйте и скачайте `setup.rsc`.
2. Загрузите его в Files роутера (WinBox/FTP).
3. `/import file=setup.rsc`, логи: `/log print follow where topics~container`.

**Способ B — bootstrap через Gist (одной командой):**
1. В конфигураторе сгенерируйте скрипты и нажмите «Опубликовать в Gist».
2. Скопируйте появившуюся команду (3 строки: `/tool/fetch` + `/import` + `/file/remove`).
3. Вставьте её в терминал роутера — скрипты появятся в System -> Scripts,
   далее `/system/script/run mikrobill-setup`.
4. После успешной установки нажмите «Удалить Gist» — скрипты на роутере продолжат
   работать автономно.

`check.rsc` — диагностика роутера (device-mode, clock, DNS, диск, bridge), ничего не меняет.
`uninstall.rsc` — удаление контейнера и настроек, **данные сохраняются**.

### Повторный запуск setup.rsc — защита

`setup.rsc` **нельзя запускать поверх уже развёрнутого контейнера**: в начале скрипт
проверяет существующие артефакты (контейнер, veth, mounts, envs, чужие NAT-правила,
занятую папку) и при находках останавливается со списком в логе:

```
=== MikroBILL setup blocked: existing artifacts ===
  - container mikrobill exists
  - veth veth-mikrobill exists (...)
  ...
=== Run uninstall.rsc first (data kept), then rerun setup.rsc ===
```

Чтобы переустановить или применить новые параметры: `uninstall.rsc` (данные
сохраняются) → `setup.rsc` — установка подхватит данные с диска. Если данные на диске
есть, а контейнера нет, setup пройдёт и заново подключит существующие данные.

## Установка на Debian 13 VPS

Требования: Debian 13, x86_64, root, свободные порты 80/443/7402/3306.

```bash
curl -fsSL -o deploy.sh https://raw.githubusercontent.com/efkot-dev/mikrobill-full/main/deploy.sh
bash deploy.sh
```

Первый запуск — **с терминала** (интерактив: канал, локаль, домен, WP, логин/пароль админа;
при `curl ... | bash` скрипт откажется и попросит скачать файл). Повторный запуск
идемпотентен: вопросов нет, данные и пароли не трогаются; при выходе нового образа
скрипт сам делает repull (пересоздание контейнера, данные на mount живут).

Что делает `deploy.sh`:
- пакеты `docker.io nftables fail2ban ca-certificates` (без `--no-install-recommends`);
- `/etc/docker/daemon.json`: `{"iptables": false, "ip6tables": false}` — фильтрация
  целиком на хосте; чужой файл мержится, не перетирается;
- `docker run --network host --restart unless-stopped --stop-timeout 60`, один mount
  `/mikrobill-data` + 5 дополнительных volume (mysql/web/data/acme/cert) — контейнеру
  не нужны `mount --bind` и доп. capabilities;
- TZ контейнера = TZ хоста (иначе события «из будущего» и бан не работает);
- nftables: точечная таблица `inet mikrobill` **policy accept**, rate-limit новых
  соединений на `{80,443,7402,3306}` (60/мин, burst 20, `over`, `counter`, loopback не
  лимитируется). Чужие таблицы и `nftables.conf` не перетираются — только `include`;
- конфиг проверяется (`fail2ban-client -t`) до применения — кривой фильтр остановит
  деплой с ошибкой, а не оставит хост без защиты;
- fail2ban: два автономных jail (без `[DEFAULT]`):
  - `mikrobill` — неудачные входы WP (`POST wp-login.php → 200`), 5 попыток/10 мин → бан 1 ч;
  - `mikrobill-mysql` — штатный фильтр `mysqld-auth` по error-log MariaDB
    (`/mikrobill-data/mysql/*.err`), 3 попытки/10 мин → бан 1 ч;
  - `ignoreip = 127.0.0.1/8 ::1`, `banaction = nftables-multiport[blocktype=drop]`;
- в конце — блок «ИТОГО»: адреса, логины/пароли, пути, команды бан/разбан и шаги
  эмпирической валидации fail2ban.

Особенности VPS-варианта:
- **3306 публичный** — к БД ходит удалённый клиент биллинга MikroRemote (динамические
  IP). Защита: rate-limit + fail2ban, а не закрытие порта.
- **Админка биллинга не логирует неудачные входы** — fail2ban её не покрывает;
  защита: длинный пароль + rate-limit. Порт 7402 в fail2ban не заводится.
- **Cron внутри контейнера работает как на RouterOS** (acme-renewal + wp-cron */15) —
  осознанное решение владельца; на хосте никаких cron/демонов скрипты не создают.
- HEALTHCHECK образа (80 + 7402) исполняет Docker; первый старт покрыт start-period 600 s.

Откат:

```bash
bash undeploy.sh              # спросит подтверждение удаления данных
bash undeploy.sh --keep-data  # контейнер/образ/правила/jail убрать, данные оставить
bash undeploy.sh --yes        # без вопросов, включая данные
```

`undeploy.sh` удаляет только проектное; системные пакеты, `daemon.json`, swap, чужие
nft-таблицы и jail не трогает.

## Debian 13 без Docker (native)

Третий способ установки: всё живёт прямо в системе под systemd, без Docker.
Данные — в том же каталоге `/mikrobill-data`, что и в Docker-варианте.

**Требования:** чистый Debian 13 (trixie), amd64, root, интернет при первой установке,
порты 80/443/7402/3306 свободны. Docker-вариант на этом же хосте должен быть удалён
(`undeploy.sh --keep-data`), и наоборот.

### Установка

    curl -fsSL -o deploy-native.sh https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/deploy-native.sh
    bash deploy-native.sh

Скрипт спросит канал (stable/beta), домен, WordPress, логин/пароль админа — как в
Docker-варианте. Повторный запуск вопросов не задаёт и данные не трогает.
Первый запуск занимает несколько минут (скачивается MikroBILL и, при выборе, WordPress).

Что ставится: apache2, MariaDB, PHP 8.4 с модулями (всё из штатных репозиториев Debian),
.NET 6 runtime, WP-CLI, nftables rate-limit и fail2ban (те же правила, что в Docker-варианте).

### Управление

    systemctl status mikrobill          # ядро биллинга
    journalctl -u mikrobill -f          # его лог
    systemctl restart mikrobill         # рестарт ядра (GUI биллинга делает это сам)
    systemctl restart mikrobill-setup   # повторить настройку (ACME-retry и т.п.)

Данные: `/mikrobill-data` (mysql/ web/ data/ secrets/ acme/ cert/).
Логи Apache: `/var/log/apache2/`, MySQL: `/mikrobill-data/mysql/*.err`,
лог установки: `/mikrobill-data/setup.log`.

### Обновление и удаление

Обновление обвязки — скачать новый `deploy-native.sh` и запустить снова
(модули перекачиваются, данные живут). Сам биллинг и WordPress обновляются
своими средствами, как в Docker-варианте.

    bash undeploy-native.sh --keep-data   # удалить установку, данные оставить
    bash undeploy-native.sh --yes         # удалить всё без вопросов

Пакеты и чужие конфиги не удаляются.

### Переход с Docker-варианта

На том же хосте: `undeploy.sh --keep-data`, затем `deploy-native.sh` — данные
подхватятся (MariaDB обновится с 10.11 до 11.8 автоматически). Обратный переход
(native → Docker) не поддерживается: даунгрейд MariaDB невозможен.

## Данные (одна папка `/mikrobill-data`)

```text
RouterOS: <disk>/mikrobill/ → /mikrobill-data      VPS: /mikrobill-data → /mikrobill-data
├── entrypoint.sh   логика старта (только RouterOS, качается с RAW main)
├── entrypoint.log  лог старта
├── build-info.txt  паспорт сборки обвязки (версия/коммит/дата/компоненты)
├── secrets/        db_password, admin_password, wp_db_password, wp_admin_password (600)
├── mysql/          MariaDB (datadir; error-log <hostname>.err — здесь же)
├── data/           MikroBILL.xml, bin/, mb_channel, cert/
├── web/            PHP-часть биллинга + wp/ (WordPress)
├── acme/           состояние acme.sh (переживает repull)
├── cert/           рабочие сертификаты Apache
├── apache/         сгенерированные vhost-конфиги
├── logs/           apache-access.log, apache-error.log (VPS: проброс для fail2ban)
├── deploy.env      параметры деплоя (VPS: маркер идемпотентности, 600)
└── container/      root-dir (rootfs образа, только RouterOS)
```

## Локаль ядра (форматы дат и чисел)

По умолчанию ядро работает в `ru_RU.UTF-8` (`MB_LOCALE`): даты в описаниях операций —
`дд.мм.гггг`, дробный разделитель — запятая. Данные локалей (`ru_RU`, `en_US`) зашиты в
образ; выбор — `MB_LOCALE` на каждом старте (RouterOS: `/container/envs`, VPS: интерактив
`deploy.sh` / `deploy.env`). Можно задать `en_US.UTF-8` или `C.UTF-8` (нейтральная: точка,
24ч, без денежного формата). Если локаль не сгенерирована в образе — fallback `C.UTF-8`
с предупреждением в `entrypoint.log`. Уже записанные описания операций не меняются —
локаль влияет на новые начисления. `TZ` (часовой пояс) — отдельная переменная, от локали
не зависит.


## Переменные окружения

| Переменная | Назначение | По умолчанию |
|---|---|---|
| `MB_VERSION` | канал: `stable` / `beta` (только новая установка) | `stable` |
| `ENABLE_WP` | `1` — ставить/обслуживать WP, `0` — выключить | генератор/deploy пишут явно |
| `MB_DOMAIN` | домен: без WP = адрес ЛК; с WP = базовый домен сайта | — |
| `MB_LK_PREFIX` | префикс поддомена ЛК при WP (`lk.домен`) | `lk` |
| `WEB_URL` | явный web-адрес ядра; при WP = `https://префикс.домен` | авто |
| `DB_NAME`, `DB_USER` | имя БД и пользователь | `mikrobill` |
| `DB_PASSWORD` | пароль БД (пусто = автогенерация) | — |
| `ADMIN_LOGIN` | логин веб-админа биллинга | `Admin` |
| `ADMIN_PASSWORD` | пароль админа (пусто = автогенерация) | — |
| `CONTAINER_IP`, `CONTAINER_MASK` | переопределение автоопределения адреса (RouterOS) | авто |
| `WP_ADMIN_USER` / `WP_ADMIN_PASS` / `WP_DB_PASS` | переопределение WP-кредов | `wpadmin` / secrets |
| `WP_ADMIN_NETWORKS` | доп. CIDR, которым разрешён wp-admin | — |
| `MB_HOST_NETWORK` | `1` — VPS host-network: отключает авто-`Require ip` служебной сети | ставит `deploy.sh` |
| `MB_LOCALE` | локаль ядра: форматы дат/чисел в описаниях операций (.NET → ru-RU) | `ru_RU.UTF-8` |
| `TZ` | часовой пояс контейнера | VPS: ставит `deploy.sh` с хоста |

Домены задаются **только через env**. Файла `domains.conf` нет.
Смена домена на живой установке = правка env контейнера + рестарт.

## Пароли

Задаются через поля генератора (RouterOS) или интерактив `deploy.sh` (VPS). Если поле
пустое — пароль генерируется при первом старте и лежит в `secrets/`. Пароль из env
перезаписывает файл при каждом старте (ротация через env).
Логины: биллинг — `Admin`, WordPress — `wpadmin`.

## Порты

80/443 — веб + ACME, 7402 — ядро/MikroREMOTE, 3306 — БД.
- **RouterOS:** NAT 3306 опционален, **не открывайте 3306 наружу без filter-правила**.
  Порт 80 не должен быть занят сервисом www: `/ip/service/set www disabled=yes`.
- **VPS:** все порты слушаются на хосте напрямую (host-network). 3306 публичный по
  дизайну (MikroRemote), прикрыт rate-limit + fail2ban.

## HTTPS и WordPress: сценарии

Режим выбирается по env: задан `MB_DOMAIN` при включённом WP — сертификат, vhost и
продление ведёт **обвязка контейнера** (acme.sh + cron; acme.sh ставит установщик
MikroBILL). Без WP сертификат делает **сам биллинг** через GUI. Смешивать нельзя: при
WP ядро ОБЯЗАТЕЛЬНО переведено в GUI в режим «HTTPS на внешнем хостинге», иначе два
владельца сертификата конфликтуют.

### Сценарий 1. Только ЛК, без сайта (типичный старт)

1. Галка WP выключена; домен указан как адрес ЛК (например `example.com`).
2. DNS: A-запись `example.com` → белый IP; NAT 80/443 на контейнер (RouterOS).
3. Установка. Биллинг работает по HTTP.
4. В GUI биллинга: HTTPS = ACME, указать домен, выпустить сертификат (два клика).
   Ядро само пропишет vhost и включит HTTPS. Обвязка не вмешивается.

### Сценарий 2. ЛК уже работает, добавить сайт WP позже

Биллинг не переустанавливается; достаточно правки env и рестарта контейнера.

1. **DNS заранее.** A-записи `lk.example.com`, `www.example.com`, `example.com` → белый IP.
2. **GUI биллинга → HTTPS = «на внешнем хостинге».** Ядро перестаёт вести сертификат.
3. **Правка env:** `ENABLE_WP=1`, `MB_DOMAIN=example.com`, `MB_LK_PREFIX=lk`,
   `WEB_URL=https://lk.example.com`. ЛК переезжает на `lk.example.com` — это ожидаемо
   и безопасно: ссылки в биллинге относительные.
4. **Рестарт контейнера.** Обвязка выпустит мультидоменный сертификат, поднимет vhost
   (ЛК + сайт + www-редирект) и скачает свежий WordPress.
5. Если DNS ещё не propagated и выпуск не удался — он повторится на следующем старте
   и далее по cron; биллинг при этом продолжает работать.

### Сценарий 3. Сразу ЛК + WP при установке

1. DNS заранее: A-записи `lk.example.com`, `www.example.com`, `example.com` → белый IP;
   в конфигураторе нажмите «Проверить DNS».
2. Включите WP, укажите домен и префикс ЛК — генератор (или `deploy.sh`) запишет все
   env, включая `WEB_URL=https://lk.example.com`.
3. В GUI биллинга выберите HTTPS = «на внешнем хостинге» (установщик не может сделать
   это за вас — это ручной клик).
4. Установка. Контейнер скачает биллинг и WordPress, выпустит сертификат и поднимет
   ЛК + WP по HTTPS в том же старте.

### Требования DNS и сети (все сценарии)

- Каждое имя в сертификате должно резолвиться в **белый IP** до выпуска.
- Порт 80 свободен от сервиса `www` RouterOS; HTTP-01 идёт через webroot `/var/www/html`.
- Первому старту нужен доступ к `mikro-bill.com` и (при WP) `wordpress.org`;
  дальше интернет для работы биллинга не требуется.

## Обновление и удаление

Релизы обвязки — **ручная сборка** (workflow dispatch), semver `X.Y.Z`. Теги образа:
`X.Y.Z`, `X.Y`, `sha-<7>`; `latest` обновляется только по флагу `promote_latest`
(его тянут setup.rsc и deploy.sh). Версия биллинга в образ не входит — выбирается
`MB_VERSION` при первом старте. Актуальный релиз: см. GitHub Releases.

- **RouterOS:** `uninstall.rsc` (данные сохраняются) → `setup.rsc` с новым образом —
  данные подхватятся. Полное стирание данных — отдельная строка-комментарий, вручную.
- **VPS:** скачать **обновлённый** `deploy.sh` и запустить снова — он сам сделает pull и
  пересоздаст контейнер (repull). Образ и скрипт обновляются вместе: образ несёт правки
  entrypoint/модулей, скрипт — правки хоста (jail, nft, TZ).
- Сам биллинг и WordPress после установки обновляются штатно: биллинг — своими
  средствами, WP — через админку. Миграции со старых релизов не пишутся —
  несовместимое закрывается repull, данные на mount живут.

## Ограничения

- Только `linux/amd64`; ARM не поддерживается.
- Первый старт требует интернета; рестарты после установки — без сети.
- RAM: prefork Apache ограничен 15 воркерами, PHP memory_limit 256M — тюнинг под
  маломощные устройства; на VPS при запасе RAM можно поднять лимиты в образе.
- Бан fail2ban вешается на IP: за CGNAT один адрес = много людей; само-локаут лечится
  с консоли (`fail2ban-client set <jail> unbanip <IP>`).
