# Muhoort-Wiki - developer notes

**Author**: Milind Gupta - **License**: BSD 3-Clause

This file is for developers (and Claude Code) working on the code. Users and
administrators: see `README.md` and `DEPLOYMENT_GUIDE.md`.

## What the project is

A TiddlyWiki Classic plugin (`zzz_RemoteStoragePlugin.js`) plus its production server
(`openresty-server/`, OpenResty + Lua + PostgreSQL). Each user has their own wiki file.
Tiddlers marked **remote** live on the server, with users, groups, ownership and
per-group access. The server is reached only through Tailscale.

| Part | Language | Where |
|---|---|---|
| Plugin (runs in the user's wiki file, from `file://`) | JavaScript (ES5, jQuery, TiddlyWiki Classic API) | `zzz_RemoteStoragePlugin.js` |
| Server | Lua on OpenResty, PostgreSQL via pgmoon | `openresty-server/` |
| Admin panel | Plain HTML/CSS/JS, no framework, no inline script (CSP) | `openresty-server/html/admin/` |
| Deployment and console tools | Bash + Lua (`resty`) | `openresty-server/deployment/`, `openresty-server/tools/` |
| API tests | Node.js 18+, no npm packages | `access-server/tests/` |

**Languages: Lua (mostly) and JavaScript only.** No Python, not even one-liners in scripts
(use `resty -e` with `cjson` instead).

## Repository layout

```
README.md, DEPLOYMENT_GUIDE.md, CLAUDE.md, LICENSE
zzz_RemoteStoragePlugin.js        plugin source (master copy)
openresty-server/                 THE server (deployed as ~/tiddlyWiki/backend)
  conf/nginx.conf                 listen lines between LISTEN-BEGIN/END (rewritten on deploy), env lines, locations
  root.lua                        entry point of every request: CORS, route loop, JSON 404/500
  controllers/tiddly/remote/
    controller.lua                route table: { uri = <Lua pattern>, handler }
    handlers/*.lua                health, session, tiddlers, search, account, groups, admin, wiki
  auth.lua acl.lua storage.lua users.lua requests.lua sessions.lua loginlimit.lua crypto.lua db.lua
  request.lua response.lua settings.lua env_helper.lua log_helper.lua globals.lua
  models/postgresql/              migration runner + tiddly/remote/migrationList.lua (the tables)
  html/admin/                     admin panel
  html/wiki/                      download page, base.html (empty TiddlyWiki), plugin copy, tiddlers/*.tid
  tools/                          admin_password, backup_db, db_check, acl_check, crypto_check, make_wiki_base
  deployment/                     deploy_server, update_server, setup_tailscale, copy_repository,
                                  install_openresty, install_crontab, logrotate template, README (ops reference)
access-server/tests/              326 API tests (run.js + suites/), used against any server URL
access-server/ (rest)             earlier Node.js prototype of the same API - reference only, not deployed
remote-server-example/, test/     original example server and a dev test wiki - not used
```

## Server architecture

```
request -> nginx (conf/nginx.conf) -> root.lua -> controller.lua (first matching uri pattern)
        -> auth.required / adminOnly (auth.lua: Bearer token -> sessions -> user re-read from DB)
        -> handlers/<x>.lua -> acl.lua (may this user?) -> storage.lua / users.lua / ... -> db.lua
        -> response.lua (JSON envelope)
```

- **Static files:** `/admin/` and `/wiki/` are served by nginx from `html/` with strict
  security headers. `/wiki/download` goes through Lua (`handlers/wiki.lua`): it puts the
  plugin, the tiddler `RemoteStorageServerUrl` (`PUBLIC_SERVER_URL`, or the request's host)
  and `html/wiki/tiddlers/*.tid` into `base.html`. Copies of the plugin and the address inside
  `base.html` are left out; a `.tid` whose title is in `base.html` is skipped. On an installed
  server `base.html` is the master (plugins are added there): `copy_repository.sh` never
  overwrites it, except with `--new-wiki-base`.
- **Reply envelope** (every API answer): `{RESP: "SUCCESS"|"ERROR", CODE, MSG, DATA, META}`.
  The plugin's `unwrap()` also accepts raw JSON (older servers).
- **Auth:** `POST /api/login` returns a token. The database stores only its hash (table
  `sessions`, `SESSION_TTL` default 8 h). The user and their groups are re-read on every
  request, so disabling a user or changing groups takes effect at once.
- **Access rules (`acl.lua`):** admins may access everything. Others may see, search and
  edit a tiddler if they share at least one group with it. Tiddlers without a group follow
  `UNGROUPED_POLICY` (`admin` = admins only, the default; `everyone`). The owner (who first
  stored it) or an admin may change its groups or delete it. A new tiddler from a normal
  user gets the requested groups they belong to, else their default group.
- **Edit conflicts:** every tiddler has a `revision`. A save must send the revision it was
  based on; a mismatch gives 409 and the plugin shows a conflict message.
- **Login limit:** `loginlimit.lua` with `lua_shared_dict login_attempts`: 5 failures lock
  that username for 15 min (also for own-password changes).
- **Audit:** every admin-API change and every console tool writes a row to `audit_log`
  (console actor = `server-console`).

### API

| Route | Methods | Access |
|---|---|---|
| `/health` | GET | public: status, database, auth mode, `setupRequired`, feature list |
| `/wiki/download` | GET | public (the network itself is private) |
| `/api/setup` | POST | first administrator; only from 127.0.0.1 unless `SETUP_ALLOW_REMOTE=true` |
| `/api/login`, `/api/logout`, `/api/me` | POST, POST, GET | login / logged in |
| `/api/me/access`, `/api/me/password`, `/api/me/tiddler-groups` | GET, PUT, PUT | logged in |
| `/api/me/groups`, `/api/me/group-requests[/<id>]` | GET, POST, DELETE | logged in |
| `/api/tiddlers`, `/api/tiddlers/<title>`, `/api/search?q=` | GET, GET/PUT/DELETE, GET | logged in, filtered by `acl.lua` |
| `/api/admin/users[/<name>]`, `/api/admin/groups[/<name>]` | GET/POST, PUT/DELETE | admin |
| `/api/admin/tiddlers`, `/api/admin/tiddler-groups`, `/api/admin/tiddler-owner` | GET, PUT, PUT | admin |
| `/api/admin/group-requests[/<id>]` | GET, PUT | admin |

### Database (`models/postgresql/tiddly/remote/migrationList.lua`)

`groups` (name, visibility public/private/admin) - `users` (password_hash, is_admin,
disabled, default_group) - `user_groups` - `tiddlers` (title, text, tags, fields, owner,
revision) - `tiddler_groups` - `group_requests` - `sessions` (token_hash, expires_at) -
`audit_log`. Local (non-remote) tiddlers are never on the server. There is no tiddler
history: the nightly backup is the only way back.

## Plugin architecture (`zzz_RemoteStoragePlugin.js`)

- **Remote marker:** field `remote.storage = "true"`. Remote tiddlers are left out of the
  saved HTML file (`store.allTiddlersAsHtml` override). The file keeps only a placeholder;
  the content is loaded lazily on open (`story.displayTiddler` override).
- **Overrides:** `store.saveTiddler`, `store.deleteTiddler`, `story.displayTiddler`,
  `TiddlyWiki.prototype.search` (synchronous XHR, because TiddlyWiki and SearchOptionsPlugin
  expect results at once), `store.allTiddlersAsHtml`, `store.loadFromDiv`,
  `story.refreshTiddler`, `config.macros.toolbar.invokeCommand`.
- **`RemoteStorageAdaptor`:** getTiddlerList / getTiddler / putTiddler / deleteTiddler /
  searchTiddlers. Headers come from `getAuthHeaders()` (Bearer token; `X-API-Key` only for
  the old example server).
- **Macros (also usable in any tiddler):** `<<remoteStorage>>` (backstage settings panel),
  `<<remoteLogin>>`, `<<remoteMyAccess>>`, `<<remoteCompanyGroups>>`. Views redraw
  themselves through `refreshViews()` after a login or other change.
- **Server address:** the tiddler `RemoteStorageServerUrl` (built in by `/wiki/download`)
  wins over localStorage. Changing the URL in the panel also rewrites that tiddler.
- **Feature detection:** `/health` reports features (`revisions`, `passwordChange`,
  `loginLimit`, `signedEdits`). The plugin enables those parts only when the server has them.
- **Signed edits:** in a wiki with a login server (built-in address, a login, a remembered
  `lastUser`, or `authMode` `users`) the option `txtUserName` is the login name (after a
  logout the last user; before the first login `(not logged in)`), set in memory only. Its
  option field (sidebar, backstage -> tweak) is read-only (`config.macros.option.types.txt.create`
  wrapper). The `store.saveTiddler` override replaces modifier/creator arguments equal to the
  current option value (`signSaveArguments`); Tiddler objects are saved unchanged. The
  server ignores the names sent and sets `modifier` = logged-in user, `creator` = first
  storer (`handlers/tiddlers.lua`).
- **Upgrade from the server:** with a built-in address, the plugin fills the option
  `txtUpgradeCoreURI` (tweak "Custom URI to download TiddlyWiki core from") with
  `<address>/wiki/download` at start and in `getSourceURL` (`applyUpgradeUrl`); an own value
  typed there wins. Plugin-set values of `txtUpgradeCoreURI` and the locked `txtUserName`
  are kept out of TiddlyWiki's options cookie (`tw.options.hasDefaultValue` wrapper).
  TiddlyWiki's own upgrade writes with `window.saveFile`, a download in Chrome/Edge, so the
  plugin replaces `onClickUpgrade` / `onStartUpgrade` (`upgradeInPlace`): open and check the
  user's file through the file handles of ContinuousSavingPlugin, one backup download, merge the
  server's tiddlers into the store (`mergeServerWiki`), write, reload; every failure undoes the
  merge. A tiddler in both files keeps the user's version, except `systemConfig` tiddlers and
  `RemoteStorageServerUrl`, which come from the server (`serverWinsOnUpgrade`).
- **localStorage keys:** `RemoteStorage.serverUrl`, `.authToken`, `.username`, `.lastUser`,
  `.pendingChanges`, `.autoSync`, `.lazyLoading`, `.searchRemote`, `.cacheTimeout`, `.apiKey`.
- **Offline queue:** used when the browser reports offline (`navigator.onLine`). A server
  that is merely unreachable (for example Tailscale switched off) gives an error instead.
- The `zzz_` prefix makes it load after other plugins (SearchOptionsPlugin).

## Rules and conventions

- **House files - do not edit:** `env_helper.lua`, `log_helper.lua`, `models/postgresql/migrations.lua`,
  `config.lua`, `errorH.lua`, and the house parts of `root.lua` / `response.lua`. They are
  shared with the company's other OpenResty services (MuhoortLLM, MuhoortService). Their
  commented-out lines are part of the house versions.
- **SQL:** always `$1, $2 ...` parameters via `db.lua`; never paste values into SQL text.
  No PostgreSQL ARRAY columns in results (pgmoon needs lpeg for them); use jsonb / json_agg.
- **New setting:** default in `settings.lua`, documented line in `.env.example`, an
  `env NAME;` line in `conf/nginx.conf`, and a row in `deployment/README.md`.
- **Schema change:** append a new migration to `migrationList.lua` (with its undo part);
  never edit one that has run. `update_server.sh` runs new migrations.
- **Plugin change:** bump `|Version|` in the header **and** `version.extensions.RemoteStoragePlugin`,
  then copy the file to `openresty-server/html/wiki/zzz_RemoteStoragePlugin.js`. The two
  copies must be byte-identical (`cmp`).
- **Server change:** bump `_VERSION` in `globals.lua` (shown in every log line and by
  `update_server.sh`).
- **Line endings:** `.sh`, `.lua`, `.conf` must stay LF (`openresty-server/.gitattributes`).
- **Never commit** `.env`, `logs/`, `*_temp/`, backups or database dumps.
- Comments describe what the code does now. No development step or ticket labels.

## Development (WSL / Linux)

One-time setup and run commands: `openresty-server/README.md`. In short, in `openresty-server/`:

```bash
cp .env.example .env            # set DB_PASSWORD; the role needs CREATEDB
models/postgresql/migrate.sh    # create the database and tables
./startNginX.sh                 # foreground, http://localhost:8080 (lua_code_cache off in development)
```

Deployment rewrites `nginx.conf`: listen addresses from `NGINX_LISTEN`, `lua_code_cache on`,
`error_log ... info`, `user` and `server_name`.

## Tests

| What | Command | Notes |
|---|---|---|
| API tests (326) | `node access-server/tests/run.js --url http://localhost:8080 --admin admin --password '<pw>'` | creates and deletes `zz*` users, groups and tiddlers: **never against a server with real data**. `--list`, `--only <suite>` |
| Database check | `openresty-server/tools/run.sh tools/db_check.lua` | changes are rolled back |
| Access rules | `openresty-server/tools/run.sh tools/acl_check.lua` | no database needed |
| Password hashes | `openresty-server/tools/run.sh tools/crypto_check.lua` | |
| Wiki download | `curl -s http://127.0.0.1:8080/wiki/download \| grep -A1 'title="RemoteStorageServerUrl"'` | shows the built-in address |

## Deployment

`DEPLOYMENT_GUIDE.md` (step by step) and `openresty-server/deployment/README.md`
(technical reference: update, rollback, restore, moving servers).

Important operational facts:
- The server runs as a normal user (no root, no port 80), on `127.0.0.1` and the Tailscale
  address only. It is started at boot by cron (`@reboot`). Backups run at 02:30 server time.
- **Never start the server inside tmux** on Ubuntu 24.04. With `Linger=no` the user's
  systemd manager stops everything started in tmux about 10 s after the last SSH logout.
  `deploy_server.sh` and `update_server.sh` start the server, so after running them in
  tmux, restart it from a plain SSH session (guide, Part D).
