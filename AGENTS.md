# AGENTS.md — MikroBILL full: project context for LLMs

> **Read first in every new chat.** What this project is, where things live,
> how it builds/starts, release flow, where to put code, what not to break.
> Repo: https://github.com/efkot-dev/mikrobill-full · branch `main` · Pages configurator: https://efkot-dev.github.io/mikrobill-full/

---

## 0. Source of truth and reading order

Priority: **code > AGENTS.md > README.md**. README describes the idea and may lag (see §12).

Read these before changes (raw, branch `main`):

| File | Link |
|---|---|
| `Dockerfile` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/Dockerfile |
| `entrypoint.sh` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/entrypoint.sh |
| `modules/05-web.sh` | https://raw.githubusercontent.com/efkot-dev/mikrobill-full/refs/heads/main/modules/05-web.sh |
| module you're editing | `.../main/modules/<NN>-*.sh` |

File map: `https://api.github.com/repos/efkot-dev/mikrobill-full/git/trees/main?recursive=1`
No network → ask user to paste content, **do not guess**.

---

## 1. TL;DR

**MikroBILL** (3rd-party billing for MikroTik, site mikro-bill.com) packaged into **one Docker image** running **inside MikroTik RouterOS 7** (`/container`, not Docker Engine). This repo is not the billing itself but the **wrapper**: image + startup orchestrator + RouterOS script generator + auto-releases.

- Inside the image: Ubuntu 24.04, MariaDB, Apache 2.4 + PHP 8.4, .NET 6, WP-CLI, acme.sh, MikroBILL binary.
- MikroBILL binary is proprietary, pulled from `https://mikro-bill.com/downloads/{stable,beta}`; **not in git**.
- Single mount point: **`/mikrobill-data`** (folder on router disk).
- Startup logic is **modular**: `entrypoint.sh` (orchestrator) + `modules/00..07` (steps).
  - Orchestrator lives **on router disk** (downloaded from RAW `main` at install) and is edited without image rebuild.
  - Modules live **ONLY in the image** at `/opt/mikrobill-modules`. **No disk/env override** (removed 2026-12-03, see §12). Updating modules = new image (repull), never editing files on disk.
- Optional (`ENABLE_WP=1`) WordPress business-card site, fully **offline** from WP-bundle baked into image.
- Releases: daily GitHub Actions → Docker Hub `efkot/mikrobill-full:<DDMMYYYY>` + `latest`.
- Architecture: **`linux/amd64` only** → x86 router or CHR required. ARM not supported.
- No tests, linter, or CI container runs. Verification is manual launch only (user bakes a fresh image to test).

---

## 2. Repo map

```
/
├── AGENTS.md                        # this file (not in image: .dockerignore *.md)
├── README.md                        # user-facing docs (may lag)
├── Dockerfile                       # image build
├── entrypoint.sh                    # ORCHESTRATOR: only loads modules (image-only dir)
├── modules/                         # STARTUP STEPS, copied to /opt/mikrobill-modules
│   ├── 00-common.sh                 #   paths, env defaults, is_mounted/bind_dir/sql_escape, network autodetect
│   ├── 01-system-shims.sh           #   fake systemctl/busctl/dbus-send (no systemd)
│   ├── 02-bind-mounts.sh            #   bind-mount data to /mikrobill-data (mysql/web/data; NOT modules)
│   ├── 03-secrets.sh                #   DB/admin passwords → secrets/
│   ├── 04-mariadb.sh                #   init datadir, mysqld_safe, grants, auto-repair
│   ├── 05-web.sh                    #   Apache + ACME (file-mode) + optional WordPress (~24 KB)
│   ├── 06-mikrobill-install.sh      #   silent install / repair; WEB_URL from env/MB_DOMAIN/IP
│   └── 07-mikrobill-supervisor.sh   #   infinite supervisor loop
├── index.html                       # CONFIGURATOR (GitHub Pages), vanilla JS, ru/en
├── wp-setup.sh                      # LEGACY prototype, NOT in image (Dockerfile COPY commented out)
├── wp/mikrobill-guard.php           # mu-plugin: WP admin restrictions
├── .github/workflows/
│   ├── auto-release.yml             #   daily 03:00 UTC → image + GitHub Release
│   └── wp-bundle.yml                #   weekly Mon 04:00 UTC → wp-bundle-<hash12> Release
├── .dockerignore                    # .git .github *.tar *.docx *.md .env
└── .gitignore                       # stable.zip *.tar .env logs/
```

Branches: `main`, `add-beta` (historical). Releases/tags: `v<DDMMYYYY>` and `wp-bundle-<hash12>`.

---

## 3. How it works on router

```
User → index.html (Pages, all computed in browser)
   ├─ setup.rsc / uninstall.rsc / check.rsc  (+ bootstrap.rsc via private Gist)
   ↓ /import on router
RouterOS 7:
   /interface/veth veth-mikrobill → bridge (or routed mode)
   /container/mounts  src=<disk>/mikrobill  dst=/mikrobill-data
   /container/envs    list=mikrobill (MB_VERSION, DB_*, ENABLE_WP, ...)
   /container/add     remote-image=registry-1.docker.io/efkot/mikrobill-full:latest
                      root-dir=<disk>/mikrobill/container
                      entrypoint=/bin/bash  cmd=/mikrobill-data/entrypoint.sh   ← IMPORTANT
   /ip/firewall/nat   dst-address=<white IP> dst-port=80,443,3306,7402 → container IP
   ↓
Container: bash /mikrobill-data/entrypoint.sh (copy from RAW GitHub, downloaded at install)
   → modules from /opt/mikrobill-modules (FROM IMAGE ONLY, no disk override)
   → MariaDB + Apache + dotnet MikroBILL.dll /SERVER (supervisor = PID 1)
```

**Consequence:** `ENTRYPOINT ["/entrypoint.sh"]` in image is **not used** on router — RouterOS overrides it. Built-in copy needed for regular `docker run` and as fallback; its block 01 hands control to external copy on disk. The external copy is the **orchestrator only**; it must NOT introduce a disk module override.

---

## 4. Entry point and modules

### `entrypoint.sh` — what it does (only this)
1. If `/mikrobill-data/entrypoint.sh` exists and `MB_ENTRYPOINT_EXTERNAL != 1` → `exec bash` into it (recursion guard). **This stays** — it is the orchestrator-iteration path.
2. `set -u` — **`set -e` deliberately NOT used**, errors handled manually.
3. Once (`MB_LOG_SET`) enable log: `exec > >(tee -a /mikrobill-data/entrypoint.log) 2>&1`.
4. **`MODULE_DIR="/opt/mikrobill-modules"` (image only).** Missing dir → `FATAL`, `exit 1`. No `MB_MODULE_DIR`, no `/mikrobill-data/modules`, no `SCRIPT_DIR/modules` fallback (removed 2026-12-03).
5. `source 00-common.sh` (missing → `FATAL`).
6. Sequentially `source` modules from **hardcoded array** `01…07`. Missing any → `FATAL exit 1`.
7. If control returns → `exit 1` (never happens normally: 07 has infinite loop).

### Modules

| Module | Does | Key paths / notes |
|---|---|---|
| `00-common.sh` | path/env defaults, functions, network autodetect | `is_mounted()`, `bind_dir()`, `sql_escape()`; autodetect IP/mask from first global IPv4 interface |
| `01-system-shims.sh` | writes `/usr/local/bin/systemctl` (+copies), stubs `busctl`, `dbus-send` | `apache/httpd` → `apachectl`; `mikrobill` → flags in `/var/run`; rest → `exit 0`; `status` → 0/3 |
| `02-bind-mounts.sh` | unmounts old `/var/MikroBILL`, removes symlinks, **bind-mount** | `mysql→/var/lib/mysql`, `web→/var/www/html`, `data→/var/MikroBILL`. **Does NOT bind modules.** |
| `03-secrets.sh` | passwords: env → file, else one-time generation | `openssl rand -hex 16` (DB) / `12` (admin), `chmod 600` |
| `04-mariadb.sh` | `bind-address=0.0.0.0`, `skip-log-bin`, `skip-name-resolve`; init datadir; `mysqld_safe &`; wait ≤60s; grants; `mysqlcheck --auto-repair` | DB `utf8mb4_unicode_ci`; user on `%`, `localhost`, `127.0.0.1`; `REVOKE FILE` |
| `05-web.sh` | Apache always starts; ACME file-mode; env→domains.conf materialization; optional offline WordPress | see §7; **never crashes container** — all errors soft (`return 0 2>/dev/null \|\| exit 0`) |
| `06-mikrobill-install.sh` | detect install, prepare stable/beta, `dotnet MikroBILL.dll /SILENT_INSTALL=<json>`, web files, perms | `WEB_URL="${WEB_URL:-http://${MB_DOMAIN:-${CONTAINER_IP:-127.0.0.1}}}"`; JSON has **no https field** (cannot preset GUI HTTPS mode) |
| `07-mikrobill-supervisor.sh` | `trap TERM/INT`; infinite loop: start `dotnet …/MikroBILL.dll /SERVER &`, `wait`, parse flags, restart after 5s | writes `$PIDFILE`; flags stop/start/restart |

**Shell rules here (critical):**
- Modules are **`source`d**, not executed. `exit` in module = death of entire entrypoint. Soft exit — `return 0 2>/dev/null || exit 0`.
- Due to `set -u` any unset variable access kills startup → **always `${VAR:-}`**.
- Each module is self-contained and idempotent; restart must not wipe data.
- Comments and structure "Blocks 01…NN" — accepted style, preserve.
- **05-web.sh must keep all WP function bodies inline.** In commit `703a0fe` (2026-12-01) the bodies were replaced by a placeholder comment while calls remained → `command not found` at runtime. Restored in `694bd44` (2026-12-03) from `e2463e4`. Never re-truncate (see §12).

---

## 5. Data: disk ↔ container

```
<disk>/mikrobill/            →  /mikrobill-data          (single mount)
├── entrypoint.sh            orchestrator, downloaded from RAW main at install
├── entrypoint.log           startup log (tee)
├── secrets/                 db_password, admin_password, wp_db_password, wp_admin_password (600)
├── domains.conf             optional: LK + WP domains (first = LK, order = ACME -d order)
│                            may carry "# generated: domain=X prefix=P" marker (see §6/§7)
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
└── container/               root-dir (image rootfs), created by RouterOS
```

**No `modules/` on disk.** Modules are image-only (`/opt/mikrobill-modules`). If a stale `/mikrobill-data/modules/` exists from an old hotfix, it is **ignored** by current entrypoint; removal is optional hygiene, not required for correctness.

In image (not on disk): `/opt/mikrobill-installer` (unpacked stable), `/opt/mikrobill-beta.zip`,
`/opt/wp-installers` (+ `manifest.json`, `BUNDLE_HASH`), `/opt/mikrobill-modules`, `/root/.acme.sh`, `/usr/local/bin/wp`, `/usr/share/dotnet`.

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
| `secrets/wp_db_password`, `secrets/wp_admin_password` | WP passwords read from file | generated at first WP install |
| `/var/MikroBILL/bin/MikroBILL.dll` | install not needed | `NEED_INSTALL=1` |
| `/var/MikroBILL/MikroBILL.xml` | install not needed | **`NEED_INSTALL=1` — deletion = reinstall** |
| `/var/MikroBILL/mb_channel` | channel fixed; `MB_VERSION` affects **only fresh install** | written after successful install |
| `$WEB_DIR/web.ver` | web from `bin/web` not copied | `cp -rT /var/MikroBILL/bin/web → $WEB_DIR` |
| `$WP_DIR/wp-config.php` | WP installed → only upgrade/maintenance | offline first install |
| `$WP_DATA/.wp_bundle_hash` vs `/opt/wp-installers/BUNDLE_HASH` | equal → no upgrade | different → `wp_upgrade` |
| `domains.conf` first line `# generated: domain=X prefix=P` | auto-generated from env; rewritten when env fingerprint changes | file is **manual** (hand-written or RSC-seeded) → env never overwrites it |
| `/var/run/mikrobill.{start,stop,restart}`, `.pid` | supervisor control via systemctl shim | — |

---

## 7. Configuration sources

### Domains (05-web.sh) — three modes
- **file-mode** (`domains.conf` exists, non-empty): source of truth. First name = LK, rest = WP candidates (first www/apex family). Container owns ACME/https.conf/cron. **MikroBILL GUI must be set to "HTTPS на внешнем хостинге"** (passive), otherwise two owners of cert/vhost conflict.
- **legacy-mode** (no `domains.conf`, valid core cert with SAN): domains from certificate SAN (issued by MikroBILL via GUI ACME). MikroBILL owns ACME/https/cron. Compatibility path for older installs.
- **none-mode** (no domains source): only base web of core, WP not served.

### domains.conf materialization from env (05 block 03a, added 2026-12-03)
Runs only when `ENABLE_WP != 0` and `MB_DOMAIN` non-empty (WP-off domain goes to installer 06, not here):
1. Normalize `MB_DOMAIN` / `MB_LK_PREFIX` (lowercase, strip whitespace/CRLF); prefix default `lk`.
2. Validate: domain regex `^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$`; prefix label regex, `www` reserved/rejected. Invalid → `err`, no file written, fall through to none/legacy (container lives).
3. File absent → write `P.X`, `www.X`, `X` + marker `# generated: domain=X prefix=P`.
4. File present **with marker**, fingerprint differs → regenerate (env change propagates).
5. File present **without marker** (manual or RSC-seeded) → never touch, log "manual file wins".
6. Env removed → keep existing file (don't break working install).

LIST parsing hardened (applies to manual files too): strip BOM (`sed '1s/^\xEF\xBB\xBF//'`), strip CR, lowercase, tabs/spaces→newlines, **filter `^#` comments** (marker must not become a "domain"), dedup preserving order (`awk '!seen[$0]++'`).

### Secrets (03-secrets.sh + 05)
- DB/admin passwords: env → file, else one-time generation in `secrets/`.
- WP passwords: same pattern in `secrets/wp_*_password`. **WP admin login default `wpadmin`** (`WP_ADMIN_USER`), password file `secrets/wp_admin_password` (24 hex). Not `operator` (that was legacy `wp-setup.sh`), not `Admin` (that is the billing GUI login).

### Env vars
| Var | Consumer | Notes |
|---|---|---|
| `MB_VERSION` | 06 | stable/beta, **only fresh install** |
| `DB_PASSWORD` / `ADMIN_PASSWORD` | 03 | optional, override secrets |
| `DB_NAME` / `DB_USER` | 00/04/05/06 | default `mikrobill` |
| `ADMIN_LOGIN` | 06 | billing GUI admin, default `Admin` |
| `ENABLE_WP` | 05 | 1=on, 0=kill-switch (early return), default=1 (auto by cert/domains) |
| `CONTAINER_IP` / `CONTAINER_MASK` | 00/05/06 | optional override; autodetected from interface |
| `WEB_URL` | 06 | explicit web_url for core; overrides MB_DOMAIN/IP fallback |
| `MB_DOMAIN` | 05 (materialization) + 06 (WEB_URL fallback) | **dual consumer** — see §12 gotcha |
| `MB_LK_PREFIX` | 05 (materialization) | default `lk`; `www` reserved |
| `WP_ADMIN_USER` / `WP_ADMIN_PASS` / `WP_DB_PASS` | 05 | optional overrides; else secrets files |
| `WP_ADMIN_NETWORKS` | 05 | extra CIDRs allowed to wp-admin |

**Removed / legacy:** `WP_DOMAIN` (old wp-setup.sh), `MB_MODULE_DIR` (module override removed). `wp-setup.sh` defaults (`operator`, PORT 8080, `/var/www/site`) are **not current**.

### HTTPS mode ownership (critical)
- file-mode → core GUI **must** be "external hosting"; container owns cert.
- legacy-mode / WP-off-with-domain → core GUI ACME; core owns cert.
- **Installer cannot preset this** (`INSTALL_JSON` has no https field). The GUI switch is a manual user step; generator prints the instruction. Do not attempt to patch core config from the wrapper.

### Deployment scenarios (README numbering)
1. **LK only, no WP** — domain = LK address, no `domains.conf`; core does ACME via GUI.
2. **Upgrade: add WP later** — DNS for 3 names → GUI "external hosting" → `domains.conf` (manual or via pending upgrade mini-script) → restart. LK moves to `P.X`.
3. **Fresh LK + WP** — generator seeds `domains.conf` (`wpen` + `wpdomain` + `wplkprefix`), GUI "external hosting", install. Container issues cert + installs WP in same start.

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
`wp-bundle` (Mon 04:00) → nearest `auto-release` (03:00) picks up new hash → image rebuild → 05 sees different `BUNDLE_HASH` on restart → offline WP upgrade.
**Editing `wp/mikrobill-guard.php` changes bundle_hash** and triggers image rebuild + WP upgrade for all within a day.

### Local build
`docker build .` **fails without context files**: need `stable.zip`, `beta.zip`, `wp-bundle.zip` in root (CI provides them; not in git). `.gitignore` has only `stable.zip` — `beta.zip`/`wp-bundle.zip` not ignored, don't commit accidentally.
Inside container uses `mount --bind`, so local run requires mount rights (`--cap-add SYS_ADMIN` / `--privileged`); no autotests. **User verifies by baking a fresh image**, not by disk hotfixes.

---

## 9. `index.html` — contract with router

Single file, vanilla JS, ru/en (`I18N`), all computed locally. Published from `main` via GitHub Pages.

Constants: `DOCKER_IMAGE='registry-1.docker.io/efkot/mikrobill-full:latest'`,
`ENTRYPOINT_URL='https://raw.githubusercontent.com/<user>/<repo>/main/entrypoint.sh'`.

Fields → defaults: `storage` (required select), `folder=mikrobill`, `cname=mikrobill`, `usebridge=✓`, `bridge=bridge`, `ip=192.168.88.10`, `mask=24`, `gw=192.168.88.1`, `nat=✓`, `whiteip=∅`, `boot=✓`, `mver=stable`, `dbpass/adminpass=∅`, WP: `wpen`, `wpdomain`, **`wplkprefix=lk|cabinet|kab|ab|custom` (presets + custom already exist)**.

**Export always CRLF** — RouterOS reads files as Windows-text. Scripts ASCII only (no Cyrillic), result in `:log`.

`setup.rsc` does: preflight (clock ≥2024, DNS, container package, disk, free space ≥1 GB / ≥2 GB with WP, bridge) → folder creation → write-probe → `/tool/fetch` fresh `entrypoint.sh` → veth (+bridge port or routed-mode with masquerade) → `/container/mounts` → envs → `/container/add ... shm-size=256.0MiB logging=yes entrypoint=/bin/bash cmd=/mikrobill-data/entrypoint.sh` → start → one dstnat-rule on white IP (80,443,3306,7402) with comment `mb-<name>-nat`.

Env actually written: `MB_VERSION`, optionally `DB_PASSWORD`/`ADMIN_PASSWORD`; if WP → `ENABLE_WP=1`, **`domains.conf` seeded** (if fields filled). Generator does **not** create `/mikrobill-data/modules` and does **not** set `MB_MODULE_DIR`.

`uninstall.rsc`: stop → delay 10s → remove container, envs, mounts, **own** NAT by comment `mb-<name>`, address/bridge port/veth, `container` folder. **Data kept**; wipe — commented line, manual only.
`check.rsc`: read-only + `/disk/test direction=read` (never `write`).
Gist: private gist from bot account, token **obfuscated in client** (XOR), files `setup/uninstall/check` + `bootstrap.rsc`; bootstrap registers `mikrobill-setup` / `mikrobill-uninstall` / `mikrobill-check` in System → Scripts; gist deletion button.

### Pending generator work (design agreed 2026-12-03, NOT yet in code)
- **DoH DNS gate in browser** (Cloudflare + Google fallback, type A): stage A — base domain resolves (+ matches white IP if set) to enable WP checkbox; stage B — all 3 names (`P.X`, `www.X`, `X`) pass to enable RSC/gist/mini-script output. White IP set → must be among A records (extra IPs = warning). No white IP → resolution-only gate. Both DoH unreachable → stop. IDN rejected in v1 (ASCII/punycode only).
- **WP checkbox disabled** when domain empty or resolution failed.
- **Emit `WEB_URL=https://P.X` when WP on** (overrides 06 `MB_DOMAIN` fallback so core web_url = LK address, not bare domain). WP-off + domain → emit `MB_DOMAIN` only (06 builds `http://X`, core does ACME). WP-off + no domain → as today.
- **Upgrade mini-script** (scenario 2): set envs / seed `domains.conf` + stop/start + GUI "external hosting" instruction. **Open decision:** env-materialization (05 block 03a) vs RSC seeding for the upgrade path — reconcile before coding (see §12/§16).
- Print GUI HTTPS-switch instruction (cannot be automated, §7).

---

## 10. Where to put new + recipes

| Task | Where |
|---|---|
| startup step | new `modules/NN-*.sh` + edit `MODULES` array in `entrypoint.sh` (see warning below) |
| common paths/functions | `modules/00-common.sh` |
| DB logic / grants | `modules/04-mariadb.sh` |
| Apache / ACME / WordPress | `modules/05-web.sh` (**not** `wp-setup.sh`) |
| MikroBILL install/channels | `modules/06-mikrobill-install.sh` |
| process behavior, signals | `modules/07-mikrobill-supervisor.sh` + shim in 01 |
| packages, PHP/.NET/WP-CLI/acme.sh versions | `Dockerfile` |
| WP bundle composition | `.github/workflows/wp-bundle.yml` (+ `05-web.sh` in sync) |
| form fields / RouterOS scripts | `index.html` (`cfg`, `validate`, `buildSetup`, `I18N` **ru and en**) |
| WP admin perms | `wp/mikrobill-guard.php` |

**⚠ Adding/renaming module = breaking change.** Module list is hardcoded in `entrypoint.sh`, which lives **on disk of already installed routers** and updates only when `setup.rsc` re-runs (fetches RAW `main`). New module won't run on old routers; new disk-orchestrator with old image gives `FATAL: module not found` and container dies. Any module list/name change requires explicit compatibility decision.

**Recipes**

*New env variable:* default in `00-common.sh` (or `${VAR:-}` at consumer) → use in module → field + `buildSetup` + `I18N`(ru/en) in `index.html` if user-settable → table §7 → README if needed. Check: clean first start **and** restart with existing data.

*Editing `entrypoint.sh`:* keep `set -u`, both guard flags (`MB_ENTRYPOINT_EXTERNAL`, `MB_LOG_SET`), `source` semantics, final `exit 1`. **Modules always from `/opt/mikrobill-modules` — do NOT re-add any disk/env/search-order fallback.** Remember file arrives on router from RAW `main` **without image rebuild** → must work with old images (the image module dir always exists).

*Editing `05-web.sh`:* WP errors must not crash container (`return 0 2>/dev/null || exit 0`); keep `.wp_bundle_hash` marker and offline principle (no runtime downloads); **keep all WP function bodies inline** (never replace with placeholder comments); keep domains.conf marker semantics (§6/§7).

*Changing WP component version:* only via `wp-bundle.yml`; hash changes automatically; don't create manual tags.

*Editing `index.html`:* update ru **and** en, keep CRLF and ASCII in `.rsc`, don't break `mb-<name>` NAT tagging (uninstall relies on it).

---

## 11. Rules for LLM

**MUST**
1. Read §0 files and target module **before** suggestions; say what was read.
2. Reference only real paths/functions from code.
3. Minimal diffs; preserve "Blocks 01…NN" style, Russian comments in modules, `set -u`, `${VAR:-}`.
4. Preserve idempotency (§6) and soft WP module behavior.
5. Remember: `entrypoint.sh` from disk (RAW `main`), **modules from image ONLY** (no override); version skew (§10).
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
9. **Don't re-add module disk/env override** (`MB_MODULE_DIR`, `/mikrobill-data/modules`, `SCRIPT_DIR/modules`) — removed by design 2026-12-03 to prevent stale-disk desync.
10. **Don't replace 05 WP function bodies with placeholder comments** (caused runtime `command not found`, §12).
11. Don't attempt to preset core GUI HTTPS mode from the wrapper (installer has no such field, §7).

---

## 12. Known discrepancies and gotchas (verified in code)

1. **`CONTAINER_IP`/`CONTAINER_MASK`** read by 05/06 but also autodetected from interface (00). Env is override only.
2. **`wp-setup.sh` is legacy.** `COPY` in `Dockerfile` commented out; `05-web.sh` is self-sufficient. Its defaults (`operator`, PORT 8080, `/var/www/site`, DB `wordpress`) are NOT current. Candidate for deletion.
3. **Module order:** `05-web.sh` runs **before** `06-mikrobill-install.sh`; `WEB_URL` computed in 06 only inside install branch. Don't reorder without discussion.
4. **acme.sh IS in the image** (`/root/.acme.sh`), used by 05 file-mode. Earlier claim "Dockerfile doesn't install acme.sh" is **obsolete** — file-mode ACME issuance verified working 2026-12-03 (scenario upgrade test, `cert=1`). legacy-mode cert is owned by core.
5. **README incomplete:** doesn't describe all `WP_*`, modular structure, markers. Current env reference — §7.
6. **`MB_VERSION` only for fresh install.** Switching stable↔beta on live data changes nothing (only `NOTE` in log); channel stored in `mb_channel`.
7. **Deletion of `MikroBILL.xml` = reinstall trigger**, same as missing `bin/MikroBILL.dll`. Repair branch for beta **deletes `$INSTALL_DIR`** entirely.
8. **Two sources of orchestrator:** image and RAW `main`. Installed router doesn't get `entrypoint.sh` updates automatically — only `setup.rsc` re-run fetches fresh. Repull alone does NOT refresh disk entrypoint.
9. **Version = binary date `DDMMYYYY`.** Two builds same day give same tag; `force` overwrites tag and `latest`.
10. **`auto-release` depends on `wp-bundle`:** without at least one `wp-bundle-*` release job fails — expected, not a bug.
11. **`sql_escape` escapes only single quotes**; DB names inserted without backticks in 04. No validation of `DB_NAME`/`DB_USER` — don't accept user input as safe.
12. **Permissive defaults:** NAT publishes 3306; `root@127.0.0.1` empty password; `payin/actionin/news/tvin` `a=rwx`. Tighten only by request (may break installer).
13. **Gist token in client** (XOR obfuscation) — treat as public; scope `gist` only. Don't add real tokens.
14. **amd64 only.** ARM routers won't run; `check.rsc` prints architecture.
15. **No tests/linter.** `shellcheck` directives present — aim for shellcheck, CI doesn't run it.
16. **Cron-guard in 05:** `pidof cron` + `crontab -l | grep acme.sh` — file-mode only; legacy-mode cron owned by core.
17. **Flags cleaned on startup (00):** `/var/run/mikrobill.{restart,stop,start,container-stop,pid}` removed; `CONTAINER_STOP_FLAG` is variable in 07.
18. **Module disk override REMOVED (2026-12-03).** entrypoint block 04 is now fixed `/opt/mikrobill-modules`. Rationale: stale `/mikrobill-data/modules` from hotfixes overrode fresh image modules after repull → desync. User always verifies by baking a new image. If stale disk dir exists it is ignored; `rm` optional hygiene.
19. **05 WP functions loss/restore history.** `703a0fe` (2026-12-01, file-mode rewrite) replaced 11 function bodies with a placeholder comment while calls remained → `wp_first_install/wp_create_menu/wp_set_urls: command not found`. Restored `694bd44` (2026-12-03) from `e2463e4` block 09. `wp_create_menu` fixed: lookup via `WPCLI term list nav_menu --name=Main` (NOT `menu list --name`, which doesn't exist) + `core is-installed` guard. Materialization block 03a + LIST hardening committed after `694bd44`.
20. **`MB_DOMAIN` dual consumer.** 05 block 03a materializes `domains.conf` from it (WP-on only); 06 uses it as `WEB_URL` fallback (`http://MB_DOMAIN`). **If WP on and generator emits `MB_DOMAIN=X` without explicit `WEB_URL`, core gets `http://X` while LK actually lives at `P.X`.** Generator must emit `WEB_URL=https://P.X` for WP-on (pending, §9). WP-off + domain → `MB_DOMAIN` only is correct (core ACME on bare domain).
21. **domains.conf marker semantics.** `# generated: domain=X prefix=P` first line = auto from env (regenerated on env change). No marker = manual/RSC-seeded = env never overwrites. Generator currently seeds file WITHOUT marker → treated as manual → 05 materialization dormant for fresh installs. Coexistence is intentional; upgrade-path mechanism still to be reconciled (§16).
22. **HTTPS mode cannot be preset by installer.** `INSTALL_JSON` (06) has no https field. GUI switch "external hosting" (file-mode) / "ACME" (legacy) is a manual user step. Generator prints instruction; don't patch core config.
23. **Generator already has `wplkprefix` presets + custom and seeds `domains.conf`.** DoH DNS gate, `WEB_URL` emission, upgrade mini-script are **pending** (§9), not implemented. Don't assume they exist when reading `index.html`.
24. **WP admin credentials:** login `wpadmin` (default `WP_ADMIN_USER`), password `secrets/wp_admin_password`. Billing GUI admin is separate: `Admin` / `secrets/admin_password`. Legacy `operator` is dead.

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
ls /opt/mikrobill-modules                      # modules ALWAYS here (image)
cat /var/MikroBILL/mb_channel                  # installed channel
ls -l /var/MikroBILL /var/MikroBILL/bin        # core and config in place?
mysql -uroot -e "show databases;"
curl -I http://127.0.0.1/                      # Apache + MikroBILL web
systemctl status mikrobill                     # shim: 0=alive, 3=dead
cat /var/run/mikrobill.pid
cat /opt/wp-installers/BUNDLE_HASH; cat /mikrobill-data/web/wp/.wp_bundle_hash
cat /mikrobill-data/domains.conf               # check marker / order (first = LK)
cat /mikrobill-data/secrets/wp_admin_password  # WP admin password (login wpadmin)
```
Logs: startup — `/mikrobill-data/entrypoint.log`; WP — lines `[wp]` / `[wp][error]`; Apache — standard Debian logs; DB — `mysqld_safe --skip-syslog`.

Typical startup crash reasons: `/mikrobill-data` not mounted (WARNING, data won't survive recreation) · `/opt/mikrobill-modules` or `00-common.sh` missing (`FATAL`, broken image) · no `MikroBILL.dll` after install (`FATAL`) · unset variable with `set -u`.

After manual SAN issuance in core GUI (legacy) — restart container, 05 picks up certificate:
```
/container/stop [find where name=mikrobill]; :delay 10s; /container/start [find where name=mikrobill]
openssl x509 -in /etc/apache2/cert/mikrobill.crt -noout -ext subjectAltName
apachectl -S
```

Verify module override is dead (negative test): create fake `/mikrobill-data/modules/05-web.sh` with `echo OVERRIDE` → restart → `OVERRIDE` must NOT appear in log; module loads from `/opt`.

---

## 14. Security

Secrets — only in `/mikrobill-data/secrets/*` (600) and in container env; not in code/logs/fixtures.
Password from env **overwrites** file at every start — rotation via env, not file edit.
Don't expose 3306 without filter rule. Don't change `REVOKE FILE`.
WP admin restricted by mu-plugin `mikrobill-guard.php` (forbids update/install/delete/edit_files, administrator role not granted, `siteurl`/`home` protected; **WP-CLI bypasses guard** — this is how offline upgrade works).
wp-admin/wp-login additionally restricted by Apache `Require ip` to service net (`CONTAINER_IP/MASK`) + `WP_ADMIN_NETWORKS`.
WP admin login `wpadmin`, password `secrets/wp_admin_password`; billing GUI admin `Admin`, password `secrets/admin_password` — separate systems, don't confuse.

---

## 15. Relevance

File is part of code. PR changing structure, env, modules, ports, paths, markers, or CI **must** update relevant section.
Composed from `main` @ 2026-12-03 (after entrypoint module-fallback removal + 05 WP-functions restore `694bd44` + 05 env-materialization/LIST-hardening commits). Branch `add-beta` — historical, don't take as truth.

---

## 16. Compatibility policy: no migrations (since 2026-11-28)

Repo not public, single user. Update = repull image / rerun setup.rsc, not data migration.
No migration code from old releases: folder/DB/marker moves, legacy format reading, auto config conversion — forbidden.
Breaking changes (paths, DB names, module list, marker format) allowed without compat layers; note in release description "requires repull + rerun setup.rsc".
Existing migration blocks — candidates for deletion, new ones not added: 03-secrets.sh (secrets migration from data/secrets), 02-bind-mounts.sh (unmounting old /var/MikroBILL).

**Open decisions / checkpoints (before public release / external users):**
1. Version skew disk-orchestrator ↔ image-modules (§10). Module disk override removed (§12.18) eliminates one skew source; entrypoint-from-RAW vs image modules remains.
2. Whether path/DB/marker migration needed.
3. Auto-update of `entrypoint.sh` on disk (currently only `setup.rsc` re-run fetches it; repull does not).
4. **Upgrade path (scenario 2) mechanism:** env-materialization in 05 (block 03a, committed) vs RSC/mini-script seeding `domains.conf` directly. Both coexist via marker (§12.21); pick one canonical upgrade flow before coding generator (§9 pending).
5. Generator DoH DNS gate + `WEB_URL=https://P.X` emission for WP-on (§9 pending, §12.20).

Until then — don't complicate.
