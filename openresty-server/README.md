# OpenResty server (TiddlyWiki remote storage, PostgreSQL)

The production server for the RemoteStoragePlugin: OpenResty (nginx + Lua) with PostgreSQL,
built in the **house structure** of MuhoortLLM / MuhoortService (same `root.lua`,
`env_helper.lua`, `log_helper.lua`, `response.lua`, `.env` + `startNginX.sh`, migrations).
It is a port of the Node reference server in `../access-server/` - same API, same rules.
The admin panel (`html/admin/`) is the same set of files as `../access-server/public/admin/`.
On a server this folder is deployed as `backend/` by the house-style scripts in
`deployment/` - see **[deployment/README.md](deployment/README.md)**.

**Status:** step 10a - the complete API of the Node server (users mode) plus hardening:
a limit on failed logins, edit-conflict detection (tiddler "revision") and users changing
their own password (`PUT /api/me/password`). All step 09 test suites pass against it,
including the `hardening` suite (OpenResty only).
Step 14a: deployment scripts (`deployment/`), background start, nightly database backup,
and `tools/admin_password.sh` (set a password / create an administrator from the server
console). All tests also pass with `lua_code_cache on`, as the deployment sets it.
Step 14b: access through Tailscale (`deployment/setup_tailscale.sh`, part 10 of
`deploy_server.sh`); the deployment guide covers the GitHub-zip and the tar method.

## One-time setup (development, WSL)

1. Libraries (as `deployment/install_openresty.sh` does):
   `sudo opm get fffonion/lua-resty-openssl`, `sudo opm get leafo/pgmoon`, `sudo opm get 3scale/lua-resty-env`
2. A database user with the right to create its database:
   `sudo -u postgres psql -c "CREATE ROLE tiddlywiki LOGIN CREATEDB PASSWORD '<password>';"`
3. `cp .env.example .env` and put the password in `DB_PASSWORD`.
4. Create the database and tables: `models/postgresql/migrate.sh`

## Run (WSL, inside this folder)

```bash
./startNginX.sh       # starts in the foreground (daemon off) -> http://localhost:8080; Ctrl+C stops
./stopNginX.sh        # from another terminal: graceful stop
./restartNginX.sh     # reload nginx.conf (a changed .env needs stop + start)
tail -f logs/error.log
```
`lua_code_cache` is off in development (as in the house nginx.conf): a saved `.lua` file
applies with the next request. The deployment switches it on (faster; a changed `.lua` file
then needs a restart).
`./startNginXBackground.sh` starts it in the background instead (used on the server). "lua_code_cache is off" and "the user directive ... ignored" are expected.

## Migrations (house migrations.lua)

```bash
models/postgresql/migrate.sh                       # run all not yet done
models/postgresql/migrate.sh 202611241030          # up to (not including) that one
models/postgresql/migrate.sh 202611241010 CLEAN    # undo back to (not including) that one
models/postgresql/migrate.sh CLEAN                 # undo all = DELETE the database
```
The list is `models/postgresql/tiddly/remote/migrationList.lua`. On the server the house
portable Lua (`../Lua/lua-muhoort`) runs it; in development OpenResty's `resty`.

## Checks

```bash
tools/run.sh tools/crypto_check.lua                     # password hashes = Node's
tools/run.sh tools/crypto_check.lua ../tmp/access-users/users.json admin admin-pass-123
tools/run.sh tools/db_check.lua                         # tables, rules, db.lua (rolled back)
tools/run.sh tools/acl_check.lua                        # the access rules (no database needed)
```

## Server-console tools

```bash
tools/admin_password.sh <username> [--admin]   # set a password (asked, hidden) / create an administrator
tools/backup_db.sh                             # database backup -> ../backups (nightly by cron on the server)
```
Over HTTP (project root): `node verify/openresty_check.js`, and the step 09 tests:
`node access-server/tests/run.js --url http://localhost:8080` (all suites).

## Settings (.env)

| Setting | Default | Meaning |
|---|---|---|
| `DB_HOST` / `DB_PORT` / `DB_NAME` / `DB_USER` | `127.0.0.1` / `5432` / `tiddlywiki` / `tiddlywiki` | PostgreSQL |
| `DB_PASSWORD` | (required) | startNginX.sh refuses to start without it |
| `AUTH_MODE` | `users` | username/password login |
| `SESSION_TTL` | `28800` | login valid for 8 hours |
| `SETUP_ALLOW_REMOTE` | `false` | first-admin setup only from this computer |
| `UNGROUPED_POLICY` | `admin` | tiddlers without a group: `admin` or `everyone` |
| `CORS_ORIGIN` | `*` | browser origin allowed to call the API |
| `LOGIN_MAX_FAILURES` | `5` | wrong passwords for one username before it is locked |
| `LOGIN_LOCK_SECONDS` | `900` | how long it stays locked (15 minutes); a restart of nginx or an admin resetting the password unlocks |
| `DOMAIN` / `SUBDOMAIN` | `localhost` / `wiki` | log lines, the start-up banner; on the server also `server_name` |
| `NGINX_LISTEN` | `127.0.0.1:8080` | server only: listen addresses written into nginx.conf by `deployment/copy_repository.sh` (commas between several; `setup_tailscale.sh` adds the Tailscale address) |
| `BACKUP_KEEP_DAYS` | `14` | server only: days `tools/backup_db.sh` keeps backups |
| `PUBLIC_SERVER_URL` | (empty) | address built into the downloaded wiki (`/wiki/download`); empty = the address used to download. `setup_tailscale.sh` writes the Tailscale address |
| `WIKI_FILE_NAME` | `Muhoort-Wiki.html` | file name of the downloaded wiki |
Defaults live in `settings.lua`. The port is the `listen` line in `conf/nginx.conf`.

## Files

| File | From | Role |
|---|---|---|
| `conf/nginx.conf`, `conf/mime.types` | house layout | port, env lines, body size, admin panel files and headers, SSL lines for deployment |
| `root.lua` | house (= root_for_reference.lua) + CORS, prefix | entry point: route loop, JSON 500/404 |
| `env_helper.lua`, `log_helper.lua`, `globals.lua` | house (unchanged; own version string) | settings from the environment, log lines `[v= rid= ip=]` |
| `response.lua` | house + `response.array()` | envelope `{RESP "SUCCESS"/"ERROR", CODE, MSG, DATA, META}` |
| `settings.lua` | new | defaults for the settings |
| `request.lua`, `crypto.lua`, `db.lua` | port of the Node `lib/` | request body / title / query / token; PBKDF2 (lua-resty-openssl); PostgreSQL |
| `auth.lua`, `sessions.lua`, `users.lua`, `acl.lua`, `storage.lua`, `requests.lua` | port of the Node `lib/` | login check per request; login tokens (table sessions); users and groups; the access rules; tiddlers (with revisions); join requests |
| `loginlimit.lua` | new (step 10a) | failed-login counts and locks (`lua_shared_dict login_attempts`) |
| `controllers/tiddly/remote/controller.lua` | house shape | the route list |
| `handlers/health.lua`, `session.lua`, `tiddlers.lua`, `search.lua`, `account.lua`, `groups.lua`, `admin.lua` | port of the Node handlers | /health; setup, login, logout, me; the tiddler API; search; My access; company groups + join requests; the admin API (every change also in the audit_log table) |
| `models/postgresql/migrations.lua`, `config.lua`, `errorH.lua` | house (unchanged) | migration runner |
| `models/postgresql/tiddly/remote/migrationList.lua` | new, house format | the tables |
| `models/postgresql/migrate.sh`, `tools/run.sh` | new | run them with .env loaded |
| `tools/crypto_check.lua`, `db_check.lua`, `acl_check.lua` | new | checks without HTTP |
| `startNginX.sh`, `stopNginX.sh`, `restartNginX.sh` | house (+ "already running" check) | start / stop / reload |
| `startNginXBackground.sh` | new (step 14a/14b) | start in the background (server, cron at boot); waits for the Tailscale address |
| `tools/admin_password.sh` + `.lua`, `tools/backup_db.sh` | new (step 14a) | password / administrator from the console; database backup |
| `deployment/` | house deployment, adapted (step 14a) | `deploy_server.sh`, `update_server.sh`, `setup_tailscale.sh`, `copy_repository.sh`, `install_openresty.sh`, `install_crontab.sh`, `logrotate-tiddlywiki.conf`, README |
| `config/crontab.conf` | house layout | start at boot, nightly backup (added to the user's crontab) |
| `html/admin/` | copy of `access-server/public/admin/` | admin panel |
| `html/wiki/` | new (step 14c) | users' download page `/wiki/` (`index.html`, `wiki.css`), `base.html` (empty TiddlyWiki), `zzz_RemoteStoragePlugin.js` (= the top-level plugin: copy it here when the plugin changes), `tiddlers/*.tid` (starter tiddlers) |
| `handlers/wiki.lua` | new (step 14c) | `GET /wiki/download`: builds the users' wiki file with the plugin and the server address built in |
| `tools/make_wiki_base.lua` | new (step 14c) | makes `html/wiki/base.html` from any wiki file (keeps only the named helper plugins) |
