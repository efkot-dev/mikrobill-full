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
