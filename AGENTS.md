# AGENTS.md — MikroBILL full: project context for LLMs

> What this project is, where things live,
> how it builds/starts, release flow, where to put code, what not to break.
> Repo: https://github.com/efkot-dev/mikrobill-full · branch `main` · Pages configurator: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Source of truth and reading order

Priority: **code > AGENTS.md > README.md**. README describes the idea and may lag (see §12).

Read these before changes (raw, branch `main`):

File map: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`  
No network → ask user to paste content, **do not guess**.

---

## 1. TL;DR

**MikroBILL** (3rd-party billing for MikroTik, site mikro-bill.com) packaged into **one Docker image** running **inside MikroTik RouterOS 7** (`/container`, not Docker Engine). This repo is not the billing itself but the **wrapper**: image + startup orchestrator + RouterOS script generator + auto-releases.

- Inside the image: Ubuntu 24.04, MariaDB, Apache 2.4 + PHP 8.4, .NET 6, WP-CLI, MikroBILL binary.
- MikroBILL binary is proprietary, pulled from `https://mikro-bill.com/downloads/{stable,beta}`; **not in git**.
- Single mount point: **`/mikrobill-data`** (folder on router disk).
- Startup logic is **modular**: `entrypoint.sh` (orchestrator) + `modules/00..07` (steps). Orchestrator lives **on router disk** and is edited without image rebuild; modules live **in the image**.
- Optional (`ENABLE_WP=1`) WordPress business-card site, fully **offline** from WP-bundle baked into image.
- Releases: daily GitHub Actions → Docker Hub `efkot/mikrobill-full:<DDMMYYYY>` + `latest`.
- Architecture: **`linux/amd64` only** → x86 router or CHR required. ARM not supported.
- No tests, linter, or CI container runs. Verification is manual launch only.

---

## 2. Repo map

```
/
├── AGENTS.md                        # this file (not in image: .dockerignore *.md)
├── README.md                        # user-facing docs (may lag)
├── Dockerfile                       # image build
├── entrypoint.sh                    # ORCHESTRATOR: only loads modules
├── modules/                         # STARTUP STEPS, copied to /opt/mikrobill-modules
│   ├── 00-common.sh                 #   paths, env defaults, is_mounted/bind_dir/sql_escape, network autodetect
│   ├── 01-system-shims.sh           #   fake systemctl/busctl/dbus-send (no systemd)
│   ├── 02-bind-mounts.sh            #   bind-mount data to /mikrobill-data
│   ├── 03-secrets.sh                #   DB/admin passwords → secrets/
│   ├── 04-mariadb.sh                #   init datadir, mysqld_safe, grants, auto-repair
│   ├── 05-web.sh                    #   Apache + optional WordPress (largest, ~18 KB)
│   ├── 06-mikrobill-install.sh      #   silent install / repair
│   └── 07-mikrobill-supervisor.sh   #   infinite supervisor loop
├── index.html                       # CONFIGURATOR (GitHub Pages), vanilla JS, ru/en
├── wp/mikrobill-guard.php           # mu-plugin: WP admin restrictions
├── .github/workflows/
│   ├── auto-release.yml             #   daily 03:00 UTC → image + GitHub Release
│   └── wp-bundle.yml                #   weekly Mon 04:00 UTC → wp-bundle-<hash12> Release
├── .dockerignore                    # .git .github *.tar *.docx *.md .env
└── .gitignore                       # stable.zip *.tar .env logs/
```

Branches: `main`, `add-beta`. Releases/tags: 25 (`v<DDMMYYYY>` and `wp-bundle-<hash12>`).

---

## 3. How it works on router

```
User → index.html (Pages, all computed in browser)
   ├─ setup.rsc / uninstall.rsc / check.rsc  (+ bootstrap.rsc via private Gist)
   ↓ /import on router
RouterOS 7:
   /interface/veth veth-mikrobill → bridge (or routed mode)
   /container/mounts  src=<disk>/mikrobill  dst=/mikrobill-data
   /container/envs    list=mikrobill (DB_*, MB_VERSION, ENABLE_WP, ...)
   /container/add     remote-image=registry-1.docker.io/efkot/mikrobill-full:latest
                      root-dir=<disk>/mikrobill/container
                      entrypoint=/bin/bash  cmd=/mikrobill-data/entrypoint.sh   ← IMPORTANT
   /ip/firewall/nat   dst-address=<white IP> dst-port=80,443,3306,7402 → container IP
   ↓
Container: bash /mikrobill-data/entrypoint.sh (copy from RAW GitHub, downloaded at install)
   → modules from /opt/mikrobill-modules (from image)
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (supervisor = PID 1)
```

**Consequence:** `ENTRYPOINT ["/entrypoint.sh"]` in image is **not used** on router — RouterOS overrides it. Built-in copy needed for regular `docker run` and as fallback; its block 01 hands control to external copy on disk.

---

## 4. Entry point and modules

### `entrypoint.sh` — what it does (only this)
1. If `/mikrobill-data/entrypoint.sh` exists and `MB_ENTRYPOINT_EXTERNAL != 1` → `exec bash` into it (recursion guard).
2. `set -u` — **`set -e` deliberately NOT used**, errors handled manually.
3. Once (`MB_LOG_SET`) enable log: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. Find modules dir: `MB_MODULE_DIR` → `/mikrobill-data/modules` → `<script dir>/modules` → `/opt/mikrobill-modules`. None → `FATAL`, `exit 1`.
5. `source 00-common.sh` (missing → `FATAL`).
6. Sequentially `source` modules from **hardcoded array** `01…07`. Missing any → `FATAL exit 1`.
7. If control returns → `exit 1` (never happens normally: 07 has infinite loop).

### Modules

| Module | Does | Key paths / notes |
|---|---|---|
| `00-common.sh` | path/env defaults, functions, network autodetect | `is_mounted()`, `bind_dir()`, `sql_escape()`; block 05: autodetect IP/mask from first global IPv4 interface |
| `01-system-shims.sh` | writes `/usr/local/bin/systemctl` and copies to `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`; stubs `busctl`, `dbus-send` | `apache/httpd` → `apachectl`; `mikrobill` → flags in `/var/run`; rest → `exit 0`; `status` → 0/3 |
| `02-bind-mounts.sh` | unmounts old `/var/MikroBILL`, removes symlinks, does **bind-mount** | `mysql→/var/lib/mysql`, `web→/var/www/html`, `data→/var/MikroBILL` |
| `03-secrets.sh` | passwords: env → file, else one-time generation | `openssl rand -hex 16` (DB) / `12` (admin), `chmod 600` |
| `04-mariadb.sh` | `bind-address=0.0.0.0`, `skip-log-bin`, `skip-name-resolve`; init datadir; `mysqld_safe &`; wait ≤60s; SQL grants; `mysqlcheck --auto-repair` | DB `utf8mb4_unicode_ci`; user on `%`, `localhost`, `127.0.0.1`; `REVOKE FILE` |
| `05-web.sh` | `apachectl start`; if `ENABLE_WP!=1` → `return 0`; else full offline WordPress | see §7 WP; **never crashes container** — all errors soft |
| `06-mikrobill-install.sh` | detect install, prepare stable/beta, `dotnet MikroBILL.dll /SILENT_INSTALL=<json>`, web files, perms | JSON: `web_path`, `web_url`, `db_ip=127.0.0.1`, `db_port=3306`, `language=ru`, `lic_accept=1` |
| `07-mikrobill-supervisor.sh` | `trap TERM/INT`; infinite loop: start `dotnet /var/MikroBILL/bin/MikroBILL.dll /SERVER &`, `wait`, parse flags, restart after 5s | writes `$PIDFILE`; flags stop/start/restart |

**Shell rules here (critical):**
- Modules are **`source`d**, not executed. `exit` in module = death of entire entrypoint. Soft exit — `return 0 2>/dev/null || exit 0` (pattern from `05`).
- Due to `set -u` any unset variable access kills startup → **always `${VAR:-}`**.
- Each module is self-contained and idempotent; restart must not wipe data.
- Comments and structure "Blocks 01…NN" — accepted style, preserve.

---

## 5. Data: disk ↔ container

```
<disk>/mikrobill/            →  /mikrobill-data          (single mount)
├── entrypoint.sh            orchestrator, downloaded from RAW main at install
├── entrypoint.log           startup log (tee)
├── secrets/                 db_password, admin_password, wp_db_password, wp_admin_password (600)
├── domains.conf             optional: LK + WP domains (first = LK, order = ACME -d order)
├── mysql/                   →  /var/lib/mysql           (bind)
├── data/                    →  /var/MikroBILL           (bind, whole!)
│   ├── MikroBILL.xml        core config (Linux version ignores /confdir=)
│   ├── bin/MikroBILL.dll    core + bin/web
│   ├── mb_channel           installed channel: stable|beta
│   └── cert/                certificates
├── web/                     →  /var/www/html            (bind)
│   ├── web.ver              marker "web files already copied"
│   ├── payin/ actionin/ news/ tvin/   (chmod a=rwx — installer requires)
│   └── wp/                  WordPress: code + .wp_bundle_hash
├── container/               root-dir (image rootfs), created by RouterOS
└── modules/                 optional: overrides image modules
```

In image (not on disk): `/opt/mikrobill-installer` (unpacked stable), `/opt/mikrobill-beta.zip`,
`/opt/wp-installers` (+ `manifest.json`, `BUNDLE_HASH`), `/opt/mikrobill-modules`, `/usr/local/bin/wp`, `/usr/share/dotnet`.

Ports (`EXPOSE`): **80** web+ACME · **443** https · **7402** core/MikroREMOTE · **3306** MariaDB.
Port 80 on router must be free from `www`: `/ip/service/set www disabled=yes`.

---

## 6. State markers (what makes startup idempotent)

| Marker | If present | If absent |
|---|---|---|
| `/mikrobill-data/entrypoint.sh` | built-in entrypoint does `exec` into it | built-in works |
| `MB_ENTRYPOINT_EXTERNAL=1` / `MB_LOG_SET=1` | don't re-enter / don't enable tee twice | — |
| `/var/lib/mysql/mysql` | datadir not initialized | `mariadb-install-db` |
| `secrets/db_password`, `secrets/admin_password` | password read from file | generated (env has priority and overwrites file) |
| `/var/MikroBILL/bin/MikroBILL.dll` | install not needed | `NEED_INSTALL=1` |
| `/var/MikroBILL/MikroBILL.xml` | install not needed | **`NEED_INSTALL=1` — deletion = reinstall** |
| `/var/MikroBILL/mb_channel` | channel fixed; `MB_VERSION` affects **only fresh install** | written after successful install |
| `$WEB_DIR/web.ver` | web from `bin/web` not copied | `cp -rT /var/MikroBILL/bin/web → $WEB_DIR` |
| `$WP_DIR/wp-config.php` | WP installed → only upgrade/maintenance | offline first install |
| `$WP_DATA/.wp_bundle_hash` vs `/opt/wp-installers/BUNDLE_HASH` | equal → no upgrade | different → `wp_upgrade` |
| `/var/run/mikrobill.{start,stop,restart}`, `.pid` | supervisor control via systemctl shim | — |

---

## 7. Configuration sources

### Domains (05-web.sh)
- **`domains.conf` exists (file-mode):** source of truth. First name = LK, rest = WP candidates. Container owns ACME/https/cron. MikroBILL GUI must be set to "external hosting" (passive).
- **`domains.conf` absent (legacy-mode):** domains from existing certificate SAN (issued by MikroBILL via GUI ACME). MikroBILL owns ACME/https.
- **No domains (none-mode):** only base web, WP not served.

### Secrets (03-secrets.sh)
- DB/admin passwords: env → file, else one-time generation in `secrets/`.
- WP passwords: same pattern in `secrets/wp_*_password`.

### Env vars (minimal set)
- `MB_VERSION` (stable/beta, only for fresh install).
- `DB_PASSWORD` / `ADMIN_PASSWORD` (optional, override secrets).
- `ENABLE_WP` (1=on, 0=kill-switch, default=auto by cert/domains).
- `CONTAINER_IP` / `CONTAINER_MASK` (optional override; autodetected from interface).

**Not in env anymore:** `DB_NAME`, `DB_USER`, `WP_DOMAIN`, `MB_DOMAIN`, `WP_LK_PREFIX` (autodetected or in `domains.conf`).

---

## 8. CI/CD and releases

### `auto-release.yml`
- Triggers: `schedule: 0 3 * * *` (daily 03:00 UTC) + `workflow_dispatch` with boolean `force`.
- **Version** = modification date of `MikroBILL.dll` inside `stable.zip` as **`DDMMYYYY`**; if binary not found → `sha-<8 hex>`.
- Decision to build: `force` → yes; tag missing on Docker Hub → yes; else yes only if body of latest `v*` release has different `wp-bundle-<hash12>`.
- Pushes to Docker Hub `<DOCKERHUB_USERNAME>/mikrobill-full:<version>` and `:latest`; GitHub Release `v<version>` with body containing `**Tag:**`, `**SHA256:**`, `**WP bundle:**` and attached `stable.zip`.

> Line `**WP bundle:** \`wp-bundle-<hash>\`` in release body — **functional marker** for bundle comparison. Format must not break.

### `wp-bundle.yml`
- Triggers: `0 4 * * 1` (Mon 04:00 UTC) + `workflow_dispatch` `force`; `concurrency: wp-bundle`.
- `bundle_hash` = sha256 of canonical string with pinned versions of core + 6 components → short 12-hex → tag `wp-bundle-<hash12>`.
- If release with tag already has `wp-bundle.zip` → build skipped (except `force`).

### Order and consequences
`wp-bundle` (Mon 04:00) → nearest `auto-release` (03:00) picks up new hash → image rebuild → user's 05-web.sh sees different `BUNDLE_HASH` on restart → offline WP upgrade.
**Editing `wp/mikrobill-guard.php` changes bundle_hash** and triggers image rebuild + WP upgrade for all within a day.

### Local build
`docker build .` **fails without context files**: need `stable.zip`, `beta.zip`, `wp-bundle.zip` in root (CI provides them; not in git). `.gitignore` has only `stable.zip` — `beta.zip`/`wp-bundle.zip` not ignored, don't commit accidentally.
Inside container uses `mount --bind`, so local run requires mount rights (`--cap-add SYS_ADMIN` / `--privileged`); no autotests.

---

## 9. `index.html` — contract with router

Single file, vanilla JS, ru/en (`I18N`), all computed locally. Published from `main` via GitHub Pages.

Constants: `DOCKER_IMAGE='registry-1.docker.io/efkot/mikrobill-full:latest'`,
`ENTRYPOINT_URL='https://raw.githubusercontent.com/<user>/<repo>/main/entrypoint.sh'`.

Fields → defaults: `storage` (required select), `folder=mikrobill`, `cname=mikrobill`, `usebridge=✓`, `bridge=bridge`, `ip=192.168.88.10`, `mask=24`, `gw=192.168.88.1`, `nat=✓`, `whiteip=∅`, `boot=✓`, `mver=stable`, `dbpass/adminpass=∅`, WP: `wpen`, `wpdomain`, `wplkprefix=lk|cabinet|kab|ab|custom`.

**Export always CRLF** — RouterOS reads files as Windows-text. Scripts ASCII only (no Cyrillic), result in `:log`.

`setup.rsc` does: preflight (clock ≥2024, DNS, container package, disk, free space ≥1 GB / ≥2 GB with WP, bridge) → folder creation → write-probe → `/tool/fetch` fresh `entrypoint.sh` → veth (+bridge port or routed-mode with masquerade) → `/container/mounts` → envs → `/container/add ... shm-size=256.0MiB logging=yes entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh` → start → one dstnat-rule on white IP (80,443,3306,7402) with comment `mb-<name>-nat`.

Env actually written: `MB_VERSION`, optionally `DB_PASSWORD`/`ADMIN_PASSWORD`; if WP → `ENABLE_WP=1`, `domains.conf` seeded (if fields filled).

`uninstall.rsc`: stop → delay 10s → remove container, envs, mounts, **own** NAT by comment `mb-<name>`, address/bridge port/veth, `container` folder. **Data kept**; wipe — commented line, manual only.
`check.rsc`: read-only + `/disk/test direction=read` (never `write`).
Gist: private gist from bot account, token **obfuscated in client** (XOR), files `setup/uninstall/check` + `bootstrap.rsc`; bootstrap registers `mikrobill-setup` / `mikrobill-uninstall` / `mikrobill-check` in System → Scripts; gist deletion button.

---

## 10. Where to put new + recipes

| Task | Where |
|---|---|
| startup step | new `modules/NN-*.sh` + edit `MODULES` array in `entrypoint.sh` (see warning below) |
| common paths/functions | `modules/00-common.sh` |
| DB logic / grants | `modules/04-mariadb.sh` |
| Apache / WordPress | `modules/05-web.sh` (**not** `wp-setup.sh`) |
| MikroBILL install/channels | `modules/06-mikrobill-install.sh` |
| process behavior, signals | `modules/07-mikrobill-supervisor.sh` + shim in 01 |
| packages, PHP/.NET/WP-CLI versions | `Dockerfile` |
| WP bundle composition | `.github/workflows/wp-bundle.yml` (+ `05-web.sh` in sync) |
| form fields / RouterOS scripts | `index.html` (`cfg`, `validate`, `buildSetup`, `I18N` **ru and en**) |
| WP admin perms | `wp/mikrobill-guard.php` |

**⚠ Adding/renaming module = breaking change.** Module list is hardcoded in `entrypoint.sh`, which lives **on disk of already installed routers** and updates only at new install. New module won't run on old routers; new disk-orchestrator with old image gives `FATAL: module not found` and container dies. Any module list/name change requires explicit compatibility decision.

**Recipes**

*New env variable:* default in `00-common.sh` (or `${VAR:-}` at consumer) → use in module → field + `buildSetup` + `I18N`(ru/en) in `index.html` if user-settable → table §7 → README if needed.  
Check: clean first start **and** restart with existing data.

*Editing `entrypoint.sh`:* keep `set -u`, both guard flags, module search order, `source` semantics, final `exit 1`; remember file arrives on router from RAW `main` **without image rebuild** → must work with old modules.

*Editing `05-web.sh`:* WP errors must not crash container (`return 0 2>/dev/null || exit 0`); keep `.wp_bundle_hash` marker and offline principle (no runtime downloads).

*Changing WP component version:* only via `wp-bundle.yml`; hash changes automatically; don't create manual tags.

*Editing `index.html`:* update ru **and** en, keep CRLF and ASCII in `.rsc`, don't break `mb-<name>` NAT tagging (uninstall relies on it).

---

## 11. Rules for LLM

**MUST**
1. Read §0 files and target module **before** suggestions; say what was read.
2. Reference only real paths/functions from code.
3. Minimal diffs; preserve "Blocks 01…NN" style, Russian comments, `set -u`, `${VAR:-}`.
4. Preserve idempotency (§6) and soft WP module behavior.
5. Remember: `entrypoint.sh` from disk (RAW main), modules from image; version skew (§10).
6. When changing env/ports/paths/bundle composition — update §5/§7/§8 and this file.
7. Not enough data → up to 3 specific questions, don't guess.
8. For each change — verification method (§13), including "first start" and "restart" scenarios.
9. Don't write migration code or backward compat with old releases (§16). Update = repull image + rerun setup.rsc.

**MUST NOT**
1. Don't change tag scheme, `**WP bundle:**` format, image names, `bundle_hash` string without explicit request.
2. Don't edit `wp-setup.sh` as "current" code or return it to `Dockerfile`.
3. Don't add network downloads in WP runtime (principle = offline from image).
4. Don't touch `MikroBILL.xml`, `bin/`, `mysql/`, `secrets/` destructively in code; don't suggest `rm` of data.
5. Don't hardcode passwords/tokens, don't log secrets, don't "decrypt" gist token in responses.
6. Don't expose 3306 publicly, don't weaken grants/`REVOKE FILE`.
7. Don't change module order or move `WEB_URL`/IP logic "quietly" (§12.3).
8. Don't treat README as truth when it conflicts with code.

---

## 12. Known discrepancies and gotchas (verified in code)

1. **`CONTAINER_IP`/`CONTAINER_MASK`** read by 05/06 but also autodetected from interface (00 block 05). Env is override only.
2. **`wp-setup.sh` is legacy.** `COPY` in `Dockerfile` commented out; `05-web.sh` declares self-sufficiency.
3. **Module order:** `05-web.sh` (WordPress) runs **before** `06-mikrobill-install.sh`, and `WEB_URL` computed in 06 only inside install branch. So on first start base WP URL may come from `CONTAINER_IP` or `http://127.0.0.1/wp`. Don't "fix" by reordering without discussion.
4. **acme.sh:** README says "acme.sh inside image" but `Dockerfile` **doesn't install it**. Only `/var/www/letsencrypt/.well-known/acme-challenge` and `/var/MikroBILL/cert` exist. Certificates handled by MikroBILL core; `cron` in image but not started by modules.
5. **README incomplete:** doesn't describe `ENABLE_WP` and all `WP_*`, modular structure, markers. Current env reference — §7.
6. **`MB_VERSION` only for fresh install.** Switching stable↔beta on live data changes nothing (only `NOTE` in log); channel stored in `/var/MikroBILL/mb_channel`.
7. **Deletion of `MikroBILL.xml` = reinstall trigger** (`NEED_INSTALL=1`), same as missing `bin/MikroBILL.dll`. Repair branch for beta **deletes `$INSTALL_DIR`** entirely.
8. **Two different "sources" of orchestrator:** image and RAW `main`. Installed router doesn't get `entrypoint.sh` updates automatically.
9. **Version = binary date `DDMMYYYY`.** Two builds same day give same tag; `force` overwrites tag and `latest`. Release `v<version>` not unique by content.
10. **`auto-release` depends on `wp-bundle`:** without at least one `wp-bundle-*` release job fails with error — this is expected, not a bug.
11. **`sql_escape` escapes only single quotes**, DB names inserted without backticks in `04-mariadb.sh`. No validation of `DB_NAME`/`DB_USER` — don't accept user input as safe.
12. **Permissive defaults:** NAT rule publishes **3306**; `root@127.0.0.1` with empty password; `payin/actionin/news/tvin` — `a=rwx`. Don't weaken further, tighten only by request (may break installer).
13. **Gist token in client** (`index.html`, XOR obfuscation) — treat as public; acceptable scope — `gist` only. Don't add real tokens to code.
14. **amd64 only.** On ARM routers image won't run; `check.rsc` prints architecture for this reason.
15. **No tests/linter.** `entrypoint.sh` has `shellcheck` directives — aim for shellcheck, but CI doesn't run it.
16. **Cron-guard in 05:** `pidof cron` + `crontab -l | grep acme.sh` — ensures cron daemon and cronjob exist in file-mode; legacy-mode doesn't need it (MikroBILL owns cron).
17. **Flags cleaned on startup (00 block 03b):** `/var/run/mikrobill.{restart,stop,start,container-stop,pid}` removed; `CONTAINER_STOP_FLAG` is now variable in 07 (file survived stop/start in RouterOS, killed next boot).

---

## 13. Debugging

On router:
```
/log print follow where topics~"container"
/container/print detail
/container/shell [find where name=mikrobill]
/system/script/run mikrobill-check
```
Inside container:
```
tail -n 200 /mikrobill-data/entrypoint.log     # full startup by modules
cat /var/MikroBILL/mb_channel                  # installed channel
ls -l /var/MikroBILL /var/MikroBILL/bin        # core and config in place?
mysql -uroot -e "show databases;"
curl -I http://127.0.0.1/                      # Apache + MikroBILL web
systemctl status mikrobill                     # this is shim: 0=alive, 3=dead
cat /var/run/mikrobill.pid
cat /opt/wp-installers/BUNDLE_HASH; cat /mikrobill-data/web/wp/.wp_bundle_hash
```
Logs: startup — `/mikrobill-data/entrypoint.log`; WP — lines `[wp]` / `[wp][error]` in it; Apache — standard Debian logs; DB — `mysqld_safe --skip-syslog`.

Typical startup crash reasons: `/mikrobill-data` not mounted (WARNING, data won't survive recreation) · no modules dir or `00-common.sh` (`FATAL`) · no `MikroBILL.dll` after install (`FATAL`) · unset variable with `set -u`.

# after manual SAN issuance in core GUI — restart container, 05 picks up certificate
/container/stop [find where name=mikrobill]; :delay 10s; /container/start [find where name=mikrobill]
openssl x509 -in /etc/apache2/cert/mikrobill.crt -noout -ext subjectAltName
apachectl -S
```

---

## 14. Security

Secrets — only in `/mikrobill-data/secrets/*` (600) and in container env; not in code/logs/fixtures.
Password from env **overwrites** file at every start — rotation via env, not file edit.
Don't expose 3306 without filter rule. Don't change `REVOKE FILE`. WP admin restricted by mu-plugin `mikrobill-guard.php`
(forbids update/install/delete/edit_files, administrator role not granted, `siteurl`/`home` protected; **WP-CLI bypasses guard** — this is how offline upgrade works).

---

## 15. Relevance

File is part of code. PR changing structure, env, modules, ports, paths, markers, or CI **must** update relevant section.
Composed from `main` @ `cbbe313` (2026-11-27). Branch `add-beta` — historical, don't take as truth.

## 16. Compatibility policy: no migrations (since 2026-11-28)
Repo not public, single user. Update = repull image / rerun setup.rsc, not data migration.
No migration code from old releases: folder/DB/marker moves, legacy format reading, auto config conversion — forbidden.
Breaking changes (paths, DB names, module list, marker format) allowed without compat layers; note in release description "requires repull + rerun setup.rsc".
Existing migration blocks — candidates for deletion, new ones not added: 03-secrets.sh block 02 (secrets migration from data/secrets), 02-bind-mounts.sh block 02 (unmounting old /var/MikroBILL).
Checkpoint "verify later" (before public release / external users): (1) version skew disk-orchestrator ↔ modules (§10); (2) whether path/DB/marker migration needed; (3) auto-update of entrypoint.sh on disk. Until then — don't complicate.
