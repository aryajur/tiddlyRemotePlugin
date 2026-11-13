# TiddlyWiki Access Server

Remote storage server for `zzz_RemoteStoragePlugin` (v1.10.0+) that adds
**users, groups and an admin panel**. It is built step by step
(see `paste_ready/` and `ACCESS_CONTROL_ROADMAP.md`).

Current state (step 08b): everything below, plus **group visibility** and **join requests**
(see "Company groups and join requests"), the **admin panel** at
`http://localhost:3001/admin/` (see "Admin panel"), **tiddler ownership** and **My access**
(step 07b, see "Ownership"), and the **admin API** (step 07, see "Admin API").

## Company groups and join requests (users mode, step 08b)

Every group has a **visibility**:

| Visibility | Who sees the group | Who can become a member |
|---|---|---|
| `public` | every logged-in user (in the wiki: backstage -> remote storage -> Company groups) | anyone: users **ask to join**, an administrator approves |
| `private` | its members and administrators | only an administrator adds people |
| `admin` | administrators only | administrators only (a normal user can never be added) |

- Groups created before step 08b (no `visibility` in `groups.json`) count as **public**.
  New groups default to **private** (API and CLI); the panel asks.
- A user asks to join a public group, with an optional message (500 characters). One
  open request per group; it can be withdrawn. Administrators approve or reject (with an
  optional reason) in the admin panel's **Join requests** tab; approving adds the group to
  the user at once (also their default group if they had none).
- Making a public group private or administrators-only closes its open requests (rejected,
  "The group is no longer open for requests"). A group cannot become administrators-only
  while normal users are members (409 names them).
- Group **names** a user may not see are left out of replies (tiddler list/get/save,
  My access): a normal user sees only their own groups and public groups. The tiddler
  keeps all its groups; access rules are unchanged.
- Asking for a private, administrators-only or missing group gives the same 404
  "No such group", so hidden group names cannot be discovered.

| Method | Path | Body | DATA |
|---|---|---|---|
| GET | `/api/me/groups` | | `{username, isAdmin, myGroups, groups:[{name, description, visibility, member, pending, canRequest}], pendingCount}` |
| POST | `/api/me/group-requests` | `{group, message?}` | `{request}` |
| DELETE | `/api/me/group-requests/<id>` | | `{request}` (status `cancelled`) |
| GET | `/api/admin/group-requests` | (`?status=pending`) | `[ {id, username, group, message, status, created, decided, decidedBy, reason} ]` |
| PUT | `/api/admin/group-requests/<id>` | `{action: "approve"\|"reject", reason?}` | `{request}` |

Request status: `pending`, `approved`, `rejected`, `cancelled` (withdrawn by the user).
Requests of a deleted user or group are removed with it.

## Admin panel (users mode, step 08)

Open `http://localhost:3001/admin/` in a browser and log in as an administrator.

| Screen | What it does |
|---|---|
| First run | With no users yet: create the first administrator (only in a browser on the server computer) |
| Login | Administrators only; a normal account gets "This account is not an administrator" |
| Users | Add, edit (groups, default group, administrator, disabled, new password), delete |
| Groups | Add, edit description and visibility, delete (a group in use shows the counts and asks again before force-deleting) |
| Join requests | Open requests from the wiki (step 08b): approve or reject with a reason; "show handled requests too" for the history |
| Tiddlers | Filter (title, tag, group, owner), "only without a group", select rows, then add / remove / set groups or set the owner |

- Plain HTML/CSS/JS in `public/admin/` (no build step), served by `server.js` from the
  same address as the API. Later served by nginx (`location /admin/`).
- The login token is kept in `sessionStorage`: closing the tab logs out of the panel.
- Everything the panel does goes through the admin API below, so all its rules apply
  (last administrator, no self-demotion, groups must exist).
- Safety: user-typed text (titles, descriptions) is inserted only as text, and the page
  is sent with a strict `Content-Security-Policy` (only `admin.js`/`admin.css` may run,
  no framing), so a title like `<img src=x onerror=alert(1)>` is shown literally.

## Ownership (users mode, step 07b)

- The user who first stores a tiddler on the server becomes its **owner** (field `owner`
  in its file, set only by the server). Older tiddlers have no owner.
- When saving a NEW tiddler, a user may choose its groups among their own groups
  (`"groups": [...]` in the PUT); without a choice it gets their default group.
- **Changing groups** of an existing tiddler: owner or administrator only. The owner can
  only choose their own groups; groups an administrator added that the owner is not in
  are kept. At least one group must remain. Other members: 403.
- **Deleting**: owner or administrator only (403 for other members; tiddlers without an
  owner: administrators only).
- Group members can still read and edit the text.

| Method | Path | Body | DATA |
|---|---|---|---|
| GET | `/api/me/access` | | `{username, isAdmin, groups, defaultGroup, owned:[{title, groups, modified}], accessible:[{title, groups, owner, modified}], counts}` |
| PUT | `/api/me/tiddler-groups` | `{title, groups:[...]}` | `{title, groups}` (owner or admin) |
| PUT | `/api/admin/tiddler-owner` | `{titles:[...], owner: "<user>" \| null}` | `{updated, notFound}` (admin) |

CLI: `node tools/tiddlers_cli.js owner "<title>" <username|none>`; `list` shows owners.

Step 06 state:
- `AUTH_MODE=apikey` (default): same features as `remote-server-example`, API-key protection.
- `AUTH_MODE=users`: username/password login with session tokens, and **group access
  control**: a user sees, opens, searches, saves and deletes only tiddlers that share a
  group with them. Administrators see everything. Tiddlers without a group are
  admin-only (`UNGROUPED_POLICY=admin`, default).

## Access rules (users mode)

| Situation | Result |
|---|---|
| User shares a group with the tiddler | full access (open, search, edit, delete) |
| User shares no group | the tiddler does not exist for them: not listed, not found by search, 404 "Tiddler not found" |
| Tiddler has no group | administrators only (or everyone with `UNGROUPED_POLICY=everyone`) |
| User creates a new remote tiddler | it gets the user's default group (or first group); a requested group must be one of the user's own |
| User with no group creates one | refused (403) |
| Normal user edits a tiddler | its groups never change, whatever the request says |
| Administrator saves with `"groups": [...]` | groups are set to that list (`[]` = admin-only) |

All rules live in `lib/acl.js`. Group changes in `users.json` apply on the next request.

## Run

```bash
cd access-server
npm install
npm start                                                   # API-key mode, port 3001, data in access-server/data/
AUTH_MODE=users DATA_DIR=../tmp/access-users npm start      # login mode
```

Options (environment variables, defaults in `lib/env_helper.js`):

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `3001` | Port to listen on |
| `DATA_DIR` | `access-server/data` | Data folder: `tiddlers/`, `users.json`, `groups.json` |
| `AUTH_MODE` | `apikey` | `apikey` = X-API-Key header (like remote-server-example); `users` = login |
| `API_KEY` | `your-secret-api-key` | Key for `apikey` mode. Set your own for anything but local tests. |
| `SESSION_TTL` | `28800` | `users` mode: how long a login is valid, in seconds (8 hours) |
| `SETUP_ALLOW_REMOTE` | `false` | `users` mode: allow `/api/setup` from other computers |
| `UNGROUPED_POLICY` | `admin` | `users` mode: tiddlers with no group are `admin` = admin-only, or `everyone` = all logged-in users |
| `CORS_ORIGIN` | `*` | Allowed browser origin |

## First administrator (users mode)

With no users yet, the server prints the command. From the server computer:

```bash
curl -X POST http://localhost:3001/api/setup -H "Content-Type: application/json" \
     -d '{"username":"admin","password":"choose-a-strong-password"}'
```

Works only once (while no user exists) and only from the server computer itself.

## Users from the command line

`tools/users_cli.js` edits `users.json` / `groups.json` directly (for tests before
the admin panel, and to reset a forgotten admin password). Use the same `DATA_DIR`
as the server:

```bash
DATA_DIR=../tmp/access-users node tools/users_cli.js list
DATA_DIR=../tmp/access-users node tools/users_cli.js add alice alice-pass-1 --groups hr,eng --default hr
DATA_DIR=../tmp/access-users node tools/users_cli.js passwd admin new-admin-pass
```

Commands: `list`, `add`, `passwd`, `groups`, `admin <name> on|off`, `disable`, `enable`, `delete`.
The last active administrator cannot be disabled, deleted or demoted.

## Tiddler groups from the command line

`tools/tiddlers_cli.js` shows and sets the groups of stored tiddlers (until the admin
panel exists, and to move existing no-group tiddlers into groups):

```bash
DATA_DIR=../tmp/access-users node tools/tiddlers_cli.js list
DATA_DIR=../tmp/access-users node tools/tiddlers_cli.js set "Test Tiddler" hr          # or hr,eng  or none
DATA_DIR=../tmp/access-users node tools/tiddlers_cli.js set-ungrouped hr               # every tiddler without a group
```

## API

Every reply: `{ "RESP": "OK"|"ERROR", "CODE": <status>, "MSG": "...", "DATA": ..., "META": { "request_id": "..." } }`

| Method | Path | Who | DATA on success |
|---|---|---|---|
| GET | `/health` | anyone | `{status, dataDir, authMode, setupRequired, ungroupedPolicy}` |
| POST | `/api/setup` | first run, server computer | `{token, user, expiresIn}` |
| POST | `/api/login` | anyone, body `{username, password}` | `{token, user, expiresIn}` |
| POST | `/api/logout` | logged in | `{}` |
| GET | `/api/me` | logged in | `{username, groups, defaultGroup, isAdmin, disabled, created, authMode}` |
| GET | `/api/tiddlers` | logged in / API key | `[ {title, modified, modifier, tags, groups} ]` (only allowed ones) |
| GET | `/api/tiddlers/<title>` | logged in / API key | the tiddler |
| PUT | `/api/tiddlers/<title>` | logged in / API key | `{success, tiddler}` |
| DELETE | `/api/tiddlers/<title>` | logged in / API key | `{success}` |
| GET | `/api/search?q=<text>` | logged in / API key | `[ {title, modified, modifier, tags, snippet} ]` |

"Logged in" = header `Authorization: Bearer <token>` (users mode). The API key is
not accepted in users mode.

## Admin API (administrators, users mode)

| Method | Path | Body | DATA |
|---|---|---|---|
| GET | `/api/admin/users` | | `[ user ]` (never password hashes) |
| POST | `/api/admin/users` | `{username, password, groups?, defaultGroup?, isAdmin?}` | `{user}` |
| PUT | `/api/admin/users/<name>` | any of `{password, groups, defaultGroup, isAdmin, disabled}` | `{user}` |
| DELETE | `/api/admin/users/<name>` | | `{deleted}` |
| GET | `/api/admin/groups` | | `[ {name, description, visibility, created, users, tiddlers, pendingRequests} ]` |
| POST | `/api/admin/groups` | `{name, description?, visibility?}` (default `private`) | `{group}` |
| PUT | `/api/admin/groups/<name>` | `{description?, visibility?}` | `{group, closedRequests}` |
| DELETE | `/api/admin/groups/<name>` | (`?force=true` if in use) | `{deleted, removedFromUsers, removedFromTiddlers}` |
| GET | `/api/admin/tiddlers` | (`?ungrouped=true`) | `[ {title, groups, owner, modified, modifier, tags} ]` |
| PUT | `/api/admin/tiddler-groups` | `{titles: [...], groups: [...], mode: "set"/"add"/"remove"}` | `{updated, notFound}` |
| PUT | `/api/admin/tiddler-owner` | `{titles: [...], owner: "<user>" \| null}` | `{updated, notFound}` |

Rules:
- There is always at least one active administrator (409 otherwise).
- Administrators cannot delete, disable or demote themselves (400: ask another administrator).
- Groups given for users or tiddlers must exist (400 "Unknown group").
- Deleting a group that is in use needs `?force=true`; it is then removed from all users
  and tiddlers (a tiddler left without a group becomes admin-only).
- Deleting or disabling a user, or resetting their password, ends their logins.
- Every change is logged: `NOTICE [req=...] ADMIN <who>: <what>`.
- Normal users get 403 "Administrator only"; in API-key mode the admin API answers 400.

Errors: 400 bad input, 401 not logged in / bad key / expired login, 403 disabled
account or setup from another computer, 404 not found, 405 wrong method,
409 conflict (setup already done; two titles map to one file name),
413 body over 50 MB, 500 server error.

## Data files

```
<DATA_DIR>/tiddlers/<title>.json   one file per tiddler (format of remote-server-example + "groups": [...])
<DATA_DIR>/users.json              { "version": 1, "users": { "<name>": { passwordHash, groups,
                                     defaultGroup, isAdmin, disabled, created } } }
<DATA_DIR>/groups.json             { "version": 1, "groups": { "<name>": { description, visibility, created } } }
<DATA_DIR>/requests.json           { "version": 1, "requests": [ { id, username, group, message, status,
                                     created, decided, decidedBy, reason } ] }   (step 08b)
```

Passwords are stored only as `pbkdf2$20000$<salt hex>$<hash hex>` (PBKDF2-HMAC-SHA256),
the same format the later OpenResty server uses. Never commit `DATA_DIR`.

## Structure (mirrors `root_for_reference.lua` for a later OpenResty port)

| Node.js file | Role | OpenResty/Lua counterpart |
|---|---|---|
| `server.js` | start-up, body reading, hands every request to root | `conf/nginx.conf` |
| `root.js` | entry point: CORS, logging, route lookup, error safety | `root.lua` |
| `controllers/tiddly/remote/controller.js` | ordered route list | `controller.lua` |
| `controllers/tiddly/remote/handlers/*.js` | one file per feature (`admin.js` = admin API) | `handlers/*.lua` |
| `lib/env_helper.js`, `lib/log_helper.js` | settings, logging | `env_helper.lua`, `log_helper.lua` |
| `lib/response.js` | envelope replies | `response.lua` |
| `lib/request.js` | body, title, query, token, method dispatch | `request.lua` |
| `lib/fileio.js`, `lib/storage.js` | files on disk | `fileio.lua`, `storage.lua` (+ index file) |
| `lib/crypto.js` | password hashing, tokens | `crypto.lua` (pure-Lua PBKDF2) |
| `lib/users.js` | users.json, groups.json | `users.lua` |
| `lib/sessions.js` | login tokens in memory | `lua_shared_dict sessions` |
| `lib/auth.js` | `required` / `adminOnly` wrappers | `auth.lua` |
| `lib/acl.js` | group access rules, which group names a user may see | `acl.lua` |
| `lib/requests.js` | requests.json (join requests) | `requests.lua` |
| `tools/users_cli.js`, `tools/tiddlers_cli.js` | command-line management | (optional `resty` scripts) |
| `public/admin/` (index.html, admin.css, admin.js) | admin panel, static files | `html/admin/` + `location /admin/` |
