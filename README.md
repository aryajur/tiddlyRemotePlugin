# Muhoort-Wiki

A company wiki built on **TiddlyWiki Classic**. Every person keeps their own wiki file on
their PC. Tiddlers (wiki pages) they mark as **remote** are stored on a central server and
are shared with the right people through **groups**. Everything else stays private in
their own file.

- **The wiki server** keeps the remote tiddlers, the user accounts and the groups in
  PostgreSQL. It is reachable only through the company's private **Tailscale** network,
  never from the public internet.
- **The plugin** (`zzz_RemoteStoragePlugin`) inside each user's wiki file talks to the
  server: login, saving, loading and searching remote tiddlers.
- **The admin panel** in the browser manages users, groups, tiddler access and join requests.

To install the server, follow **[DEPLOYMENT_GUIDE.md](DEPLOYMENT_GUIDE.md)**.

---

## How it works

```
 User's PC (Tailscale on)                              Wiki server (Linux)
 ┌──────────────────────────────┐   Tailscale VPN     ┌──────────────────────────────┐
 │ Muhoort-Wiki.html in Chrome  │  (private network,  │ OpenResty (nginx + Lua)      │
 │  - local tiddlers (own file) │   encrypted)        │  /api/...   wiki API         │
 │  - remote tiddlers ──────────┼───────────────────► │  /admin/    admin panel      │
 │ Admin panel (browser)        │                     │  /wiki/     download page    │
 └──────────────────────────────┘                     │ PostgreSQL  (all shared data)│
                                                      └──────────────────────────────┘
```

Three layers decide who sees what:

| Layer | Question | Managed in |
|---|---|---|
| **Tailscale** | May this PC reach the server at all? | Tailscale admin console |
| **Wiki login** | Who is this person? | Admin panel -> Users |
| **Groups** | Which remote tiddlers may they see and edit? | Admin panel -> Groups / Tiddlers |

## Features

**For users (in the wiki file)**
- A **remote** button on every tiddler: stores it on the server instead of in the file.
- **Log in** with a username and password, and change your own password (*My account*).
- **Groups:** choose who may see a remote tiddler; your default group is pre-selected.
- **My access:** your groups, the tiddlers you own and the tiddlers you can open.
- **Company groups:** ask to join a public group; an administrator approves the request.
- Search covers local and remote tiddlers together. Remote content loads only when it is opened.
- **Edit conflicts are detected:** if someone else saved the same tiddler first, your save
  is refused instead of overwriting their work.
- Changes made while the PC has no network connection are queued and sent when it is back.
- The server address is built into the downloaded wiki file, so users do not have to type it.
- **Edits are signed with the login name:** "modified by" and "created by" always show the
  user who logged in; the name cannot be changed by hand (after a logout: the last user;
  before the first login: "(not logged in)"). The server signs shared tiddlers itself.
- **Updates from the server:** backstage -> *upgrade* fetches the newest wiki version
  (plugins included) from the wiki server, writes it into your own wiki file and keeps your
  own tiddlers. One backup copy goes to the downloads folder. The address is
  pre-set in backstage -> *tweak* ("Custom URI to download TiddlyWiki core from").

**For administrators (admin panel at `/admin`)**
- **Users:** create, disable, reset passwords, make administrators, set groups and default group.
- **Groups:** public (anyone may ask to join), private (added by an admin) or admins only.
- **Tiddlers:** see all remote tiddlers, change their groups and owner (also many at once).
- **Join requests:** approve or reject, with a reason.
- Every administrator change is recorded in the database (audit log).

**On the server**
- Passwords are stored only as PBKDF2 hashes. A login is valid for 8 hours. A username is
  locked for 15 minutes after 5 wrong passwords.
- Nightly database backup (kept 14 days), log rotation, automatic start after a reboot.
- Console tools: reset a password, create an administrator, make a backup.

## Repository layout

| Path | What it is |
|---|---|
| `DEPLOYMENT_GUIDE.md` | **Start here:** step-by-step installation on a Linux server |
| `zzz_RemoteStoragePlugin.js` | The wiki plugin (source). An identical copy is in `openresty-server/html/wiki/` and goes into every downloaded wiki |
| `openresty-server/` | **The wiki server** (OpenResty + Lua + PostgreSQL). This is the only server that is deployed |
| `openresty-server/deployment/` | Installation and update scripts, plus `README.md` with the technical reference (update, rollback, restore, moving servers) |
| `openresty-server/html/admin/` | The admin panel |
| `openresty-server/html/wiki/` | The download page and the parts of the users' wiki file |
| `access-server/tests/` | Automated API tests (Node.js, run from a PC against a **trial** server) |
| `access-server/` (rest) | Earlier Node.js prototype of the server. Not used in production; kept for reference |
| `remote-server-example/` | The original minimal example server (no logins). Not used in production |
| `test/` | A development test wiki. Not used in production |
| `CLAUDE.md` | Developer notes (architecture and conventions) |

## Requirements

| Where | Needs |
|---|---|
| Server | Ubuntu 22.04 / 24.04, PostgreSQL 14+, a user with `sudo`, internet access. OpenResty and Tailscale are installed by the scripts if missing |
| Users' PCs | Chrome or Edge, and Tailscale logged in to the company's tailnet |
| Administrator's PC | The same, plus Node.js (only to run the automated tests on a trial server) |

## Everyday use

- **Users:** open `http://<server>:8080/wiki/`, download the wiki, open it in Chrome or
  Edge, and log in under *My account*. The download page explains the first steps.
- **Administrators:** open `http://<server>:8080/admin`.
- **Server operation** (start, stop, backups, updates): see
  [DEPLOYMENT_GUIDE.md](DEPLOYMENT_GUIDE.md), Part H.

## License

BSD 3-Clause, see [LICENSE](LICENSE).
