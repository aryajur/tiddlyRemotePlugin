# Deploying the wiki server (OpenResty + PostgreSQL) on a Linux server

One script installs everything on an Ubuntu/Debian server: OpenResty (if missing), the
database, the server files, nightly backups, start at boot, the first administrator and -
optionally - access through **Tailscale** (VPN), so only your tailnet's members can reach
the wiki. House deployment scripts (MuhoortLLM `deployment/`), adapted and made **safe for
a server shared with other services**:

| | What the scripts do | What they never do |
|---|---|---|
| Account | run as your normal login user; `sudo` only for apt, opm, Tailscale, `/etc/logrotate.d/tiddlywiki` | run nginx as root |
| Network | nginx listens on `127.0.0.1:<port>` (default 8080) and, with Tailscale, on the server's Tailscale address | open port 80/443, listen on a public address, change the firewall |
| OpenResty | build it into `/usr/local/openresty` if missing; if present: reuse it, add missing Lua libraries | rebuild or change an existing OpenResty |
| PostgreSQL | create the role `tiddlywiki` and its database `tiddlywiki` | change `pg_hba.conf`, other roles or databases; store the admin password |
| Tailscale | install it and connect the server if it is not connected yet | change an existing Tailscale connection |
| cron | ADD the wiki's lines to your crontab (between marker lines) | replace your crontab or root's |
| logs | `/etc/logrotate.d/tiddlywiki` (own file) | touch `/etc/logrotate.d/openresty` |

Layout on the server (install folder default `~/tiddlyWiki`):
```
~/tiddlyWiki-src/            the unpacked source, used to deploy / update (can be deleted afterwards)
~/tiddlyWiki/backend/        the running server (.env with the database password, mode 600)
~/tiddlyWiki/backend/logs/   error.log, access.log, nginx_start.log, backup.log
~/tiddlyWiki/backups/        nightly database backups (14 days)
~/tiddlyWiki/backend.backup.YYYYMMDD_HHMMSS/   server files before each deploy/update
~/tiddlyWiki/deployment.log  what the scripts did
```

Scripts in this folder:

| Script | Purpose |
|---|---|
| `deploy_server.sh` | first installation (10 numbered parts, the 10th = Tailscale, optional) |
| `update_server.sh` | install a newer version: backup -> stop -> copy -> migrations -> start -> check |
| `setup_tailscale.sh` | Tailscale access on its own (also called by `deploy_server.sh`) |
| `copy_repository.sh` | copy files + production nginx.conf; `--config-only` = only rewrite nginx.conf from `.env` |
| `install_openresty.sh`, `install_crontab.sh`, `logrotate-tiddlywiki.conf` | used by the scripts above |

## 1. Getting the code onto the server - two ways

Whichever way: the result is the server folder (`openresty-server`) somewhere under
`~/tiddlyWiki-src`, and the variable **`SRC`** pointing to it. All later commands use `$SRC`.
(`SRC` is forgotten when you log out - set it again in a new SSH session.)

### Method A - GitHub zip of the `main` branch (normal way for real deployments)

Uses exactly the released code; anyone can repeat it on another server.

1. On your PC: GitHub -> the repository -> branch `main` -> **Code -> Download ZIP**.
   You get `tiddlyRemotePlugin-main.zip` (it contains the whole project; only its
   `openresty-server` folder is used on the server).
2. Copy it to the server (Git Bash on your PC):
   ```bash
   scp tiddlyRemotePlugin-main.zip <user>@internal.muhoort.com:~/
   ```
3. On the server (`ssh <user>@internal.muhoort.com`):
   ```bash
   rm -rf ~/tiddlyWiki-src && mkdir ~/tiddlyWiki-src && unzip -q ~/tiddlyRemotePlugin-main.zip -d ~/tiddlyWiki-src
   SRC=~/tiddlyWiki-src/tiddlyRemotePlugin-main/openresty-server
   sed -i 's/\r$//' $SRC/deployment/*.sh
   ```
   `unzip: command not found` -> `sudo apt-get install -y unzip` first.
   If the zip has another name (another repository name or branch), the folder inside it
   has that name too: `ls ~/tiddlyWiki-src` shows it.

### Method B - pack your working copy (for testing code that is not on `main` yet)

1. On your PC (Git Bash, project root) - packs the server folder WITHOUT your development
   `.env` and logs:
   ```bash
   tar --exclude=.env --exclude=logs --exclude='*_temp' -czf tiddly-server.tgz -C openresty-server .
   scp tiddly-server.tgz <user>@internal.muhoort.com:~/
   ```
2. On the server:
   ```bash
   rm -rf ~/tiddlyWiki-src && mkdir ~/tiddlyWiki-src && tar -xzf ~/tiddly-server.tgz -C ~/tiddlyWiki-src
   SRC=~/tiddlyWiki-src
   sed -i 's/\r$//' $SRC/deployment/*.sh
   ```

The `sed` line removes Windows line endings from the scripts, in case they got some.
Neither way copies a `.env`: the database password is created on the server and never
leaves it (`.env` is git-ignored).

## 2. First deployment

**You need:** an SSH login with sudo rights on the server; the PostgreSQL admin login (a
superuser such as `postgres` - or none, if your login may use `sudo -u postgres`); for
Tailscale, the company's Tailscale account (section 3). The server must reach the Ubuntu
package mirror, and openresty.org / opm / tailscale.com if those are not installed yet.

```bash
bash $SRC/deployment/deploy_server.sh
```

| Question | Answer |
|---|---|
| Install folder | Enter (= `~/tiddlyWiki`) |
| Port | Enter (= 8080; a port already in use is refused - then e.g. 8081) |
| Server name | Enter (= internal.muhoort.com; only used in logs) |
| PostgreSQL host / port | Enter, Enter |
| PostgreSQL admin user / password | the postgres id and password you received (a wrong password -> the script tries `sudo -u postgres`) |
| Create the first administrator? | `Y`, a username, the password twice |
| Set up Tailscale access now? | `y` -> section 3 (or `N` and later `bash $SRC/deployment/setup_tailscale.sh`) |

At the end a summary is shown; every line must start with `ok`. Running it again is
safe (keeps `.env`, database, users, Tailscale).

## 3. Tailscale - access for the users

**Why:** the wiki must not be on the internet. Tailscale connects the users' PCs and the
server in a private network (a "tailnet"), encrypted (WireGuard). The wiki listens on the
server's Tailscale address (`100.x.y.z`), which exists only inside the tailnet - so only
the tailnet's members can reach it; no firewall change, plain `http://` is fine.

**Before:** one company Tailscale account (tailnet) that the server AND all users' PCs
join. Whoever manages it can invite users at https://login.tailscale.com/admin.

**On the server** (part 10 of `deploy_server.sh`, or on its own):
```bash
bash $SRC/deployment/setup_tailscale.sh
```
- installs Tailscale if missing (official installer), asks the server's Tailscale name
  (Enter = `internal`), runs `sudo tailscale up` and shows a **link: open it in a browser
  and log in with the company's Tailscale account**. If the server is already in a
  tailnet (e.g. another service), that connection is used as it is.
- adds the Tailscale address to `NGINX_LISTEN` in `~/tiddlyWiki/backend/.env`
  (e.g. `127.0.0.1:8080,100.101.102.103:8080`), rewrites nginx.conf, restarts, checks.
- writes the users' address into `PUBLIC_SERVER_URL` in `.env`, e.g.
  `http://internal.<your-tailnet>.ts.net:8080` (an address you set there by hand is kept).
- prints the **link for the users**: that address + `/wiki/` (the download page, section 3a).

**Then, once, in the Tailscale admin console** (Machines -> the server -> `...`):
**Disable key expiry.** Otherwise the server leaves the tailnet after about 6 months and
nobody can reach the wiki until someone logs it in again.

**Each user's PC:**
1. Install Tailscale (https://tailscale.com/download), log in to the company tailnet
   (accept the invitation).
2. Open the link from the administrator (`.../wiki/`) -> **Download the wiki** -> save the
   file, open it in Chrome/Edge, log in with the wiki username/password (section 3a).
3. Administrators: the admin panel is the same address + `/admin`.

**Optional - limit who in the tailnet may reach the wiki:** by default every tailnet
device can reach every other. To allow only some people, use the tailnet's Access
controls (ACLs) in the admin console, e.g. allow a group `group:wiki-users` to reach
`tag:wiki-server:8080` and tag the server. The wiki's own login is required anyway.

**Without Tailscale (administrators, emergencies):** an SSH tunnel always works:
```bash
ssh -L 8080:127.0.0.1:8080 <user>@internal.muhoort.com
```
then `http://localhost:8080/admin` on your PC (keep the SSH window open).

## 3a. The wiki file for users (`/wiki/`)

The server hands out a ready-made wiki file, so users install nothing but Tailscale:

| Address | What it is |
|---|---|
| `<server>/wiki/` | download page with short instructions (`html/wiki/index.html`) |
| `<server>/wiki/download` | the wiki file `Muhoort-Wiki.html`, built at every download |
| `<server>/wiki/zzz_RemoteStoragePlugin.js` | the current plugin, to update existing wikis |

The downloaded file = `html/wiki/base.html` (TiddlyWiki Classic 2.10 with
ContinuousSavingPlugin, SearchOptionsPlugin and any plugins the company added) + the current plugin + the tiddler
`RemoteStorageServerUrl` holding the server address + the starter tiddlers in
`html/wiki/tiddlers/*.tid` (Welcome, SiteTitle, ...; `%%SERVER_URL%%` in them becomes the
address). The plugin (1.16+) takes the Server URL from that tiddler, so users never type
it. No login is needed for `/wiki/`: the file holds no secrets, and only tailnet members
reach the server at all.

**What to send the users** (mail or chat), once they are in the tailnet:
```
Wiki: http://internal.<your-tailnet>.ts.net:8080/wiki/
Your username: anna     First password: <...>  (change it after the first login)
```

**Which address is built in:** `PUBLIC_SERVER_URL` in `.env` (set by `setup_tailscale.sh`, or
by hand to a company DNS name: `DEPLOYMENT_GUIDE.md` Part L; `setup_tailscale.sh` and
`deploy_server.sh` overwrite it);
if it is empty, the address the browser used to download. So, without `PUBLIC_SERVER_URL`,
a file downloaded through the SSH tunnel would contain `http://localhost:8080` - do not
hand that file out.

**Changing things:**
- Plugins and other tiddlers every user should get (e.g. a table of contents macro): change
  `~/tiddlyWiki/backend/html/wiki/base.html` **on the server**. It is the master copy:
  `update_server.sh` keeps it (and says so). New downloads have the change at once; existing
  users get it with backstage -> upgrade. How:
  1. download a fresh wiki from `<server>/wiki/` and open it. Do not log in: the file must
     hold no one's own tiddlers;
  2. add or change the plugins, save, and check for private text and passwords - everybody
     who can open `/wiki/` gets this file;
  3. back up the old one: `cp -p ~/tiddlyWiki/backend/html/wiki/base.html ~/base.html.old`,
     then copy the saved file over it (from the PC: `scp`). No restart needed.

  The old copies of the remote storage plugin and the server address in that file do no harm:
  the server leaves them out and adds the current ones.
  Keep a copy of the file in the repository too: a NEW server starts with the repository's.
  To replace the server's file with the repository's: `update_server.sh --new-wiki-base`.
- Welcome text, wiki title: edit `html/wiki/tiddlers/*.tid` in the repository (format:
  `title: X`, optional `tags: a b`, an empty line, then the text); takes effect with the
  next update (section 5), no restart needed for the files themselves. If `base.html` has a
  tiddler with the same title, that one is used: then change it there.
- File name: `WIKI_FILE_NAME` in `.env` (stop + start).
- TiddlyWiki core or helper plugins: make a new base (WSL or the server, inside `openresty-server`):
  `resty tools/make_wiki_base.lua <a wiki file> html/wiki/base.html --keep ContinuousSavingPlugin,SearchOptionsPlugin`

**A new plugin version:** the repository's `html/wiki/zzz_RemoteStoragePlugin.js` must be
the same as the top-level `zzz_RemoteStoragePlugin.js` - copy it there whenever the plugin
changes, before pushing. After the update (section 5), new downloads contain it; existing
users update their own wiki as the download page explains:
- plugin 1.17.1 or newer: backstage -> upgrade -> start. The wiki fetches
  `<server>/wiki/download`, downloads one backup copy of itself and writes the new version
  into the user's own file (the browser asks for that file at most once). The user's own
  tiddlers are kept; plugins (tag `systemConfig`) and `RemoteStorageServerUrl` come from the
  server, and tiddlers the user does not have are added. If saving fails or is cancelled, the file stays as it was.
  That address is shown in backstage -> tweak ("Custom URI to download TiddlyWiki core
  from"); an own address typed there wins.
- older plugins, also 1.17.0 (once, to get 1.17.1): copy the plugin text into their tiddler
  `zzz_RemoteStoragePlugin`, save, reload.
They must NOT download a new file for that: their own tiddlers live in their file.

## 4. Daily operation (on the server, `cd ~/tiddlyWiki/backend`)

| Task | Command |
|---|---|
| Is it running? | `curl -s http://127.0.0.1:8080/health` |
| Stop / start | `./stopNginX.sh` / `./startNginXBackground.sh` (also started at boot by cron; it waits up to 2 minutes for the Tailscale address) |
| Errors | `tail -n 50 logs/error.log` |
| Tailscale state | `tailscale status`, `tailscale ip -4` |
| Backup now | `tools/backup_db.sh` (nightly at 02:30 by cron, kept `BACKUP_KEEP_DAYS` = 14 days) |
| Forgotten admin password / new admin | `tools/admin_password.sh <username>` (`--admin` makes an existing user an administrator) |
| Look at the tables | `set -a; source .env; set +a; PGPASSWORD="$DB_PASSWORD" psql -h 127.0.0.1 -U tiddlywiki -d tiddlywiki` |
| Cron jobs | `crontab -l` |

**Restore a backup** (replaces the whole database content; stop the server first):
```bash
./stopNginX.sh
set -a; source .env; set +a; PGPASSWORD="$DB_PASSWORD" pg_restore -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" --clean --if-exists ../backups/<file>.dump
./startNginXBackground.sh
```

## 5. Updating to a new version

Get the new code as in section 1 (Method A: the new zip from `main`), then:
```bash
bash $SRC/deployment/update_server.sh
```
It backs up the database and the current server files, stops the server, copies the new
files (`.env`, logs, the Tailscale setting and `html/wiki/base.html` kept), runs new migrations, starts it and
checks `/health`. The wiki is unavailable for a few seconds.

## 6. Rollback

```bash
cd ~/tiddlyWiki && backend/stopNginX.sh
mv backend backend.failed && cp -a backend.backup.<YYYYMMDD_HHMMSS> backend
backend/startNginXBackground.sh
```
If the update had run a new migration, also restore the database backup made just before
it (section 4; the update printed the file name).

## 7. Moving to another server

On the new server: section 1 + 2 (and 3). Then copy the latest backup from the old server
(`scp ~/tiddlyWiki/backups/<file>.dump <user>@<new server>:~/`) and restore it on the new
one as in section 4, with `~/<file>.dump` as the file. Easiest: give the new server the
old Tailscale name (remove the old machine in the Tailscale admin console first) - then
nothing changes for the users. Otherwise each user changes the Server URL once (My account
or backstage -> remote storage -> Save): plugin 1.16 then also rewrites the address built
into their wiki file (they save the wiki afterwards).

## 8. Settings that matter on the server (`~/tiddlyWiki/backend/.env`)

| Setting | Meaning |
|---|---|
| `NGINX_LISTEN` | where nginx listens, ADDRESS:PORT separated by COMMAS: `127.0.0.1:8080` and, with Tailscale, `100.x.y.z:8080`. A bare port or `0.0.0.0` is refused. After a change: `bash $SRC/deployment/copy_repository.sh --config-only`, then `./stopNginX.sh` and `./startNginXBackground.sh` |
| `DB_*` | the database login written by deploy_server.sh |
| `BACKUP_KEEP_DAYS` | days the nightly backups are kept |
| `PUBLIC_SERVER_URL` | address built into downloaded wikis (section 3a); written by `setup_tailscale.sh`. A company name instead: `DEPLOYMENT_GUIDE.md` Part L |
| `WIKI_FILE_NAME` | file name of the downloaded wiki (default `Muhoort-Wiki.html`) |
| everything else | as in development (see the server README) |

A changed `.env` needs stop + start (a reload does not re-read it).

## 9. Removing everything again

```bash
~/tiddlyWiki/backend/stopNginX.sh
bash $SRC/deployment/install_crontab.sh --remove
sudo rm /etc/logrotate.d/tiddlywiki
cd /tmp && sudo -u postgres psql -c "DROP DATABASE tiddlywiki" -c "DROP ROLE tiddlywiki"; cd ~
rm -rf ~/tiddlyWiki ~/tiddlyWiki-src ~/tiddlyRemotePlugin-main.zip ~/tiddly-server.tgz
```
OpenResty and Tailscale stay installed (other services may use them). Only if nothing
else uses Tailscale: `sudo tailscale logout`, and remove the machine in the admin console.

## 10. Problems

| Message | Cause / fix |
|---|---|
| `$'\r': command not found` | Windows line endings: the `sed -i 's/\r$//' ...` line of section 1 |
| `Port 8080 is already used` | another program uses it: choose another port (e.g. 8081) |
| `Cannot log in to PostgreSQL as admin` | wrong admin password and no `sudo -u postgres` right; ask the server admin |
| `The new role cannot log in over 127.0.0.1` | `pg_hba.conf` allows no password logins over TCP; the server admin adds `host all all 127.0.0.1/32 scram-sha-256` (the script never changes it) |
| `Migrations failed` | `~/tiddlyWiki/migrate.log`; "Database already exists" = a database `tiddlywiki` exists that was not made by these migrations |
| `The server did not start` | `~/tiddlyWiki/backend/logs/nginx_start.log` and `logs/error.log` (e.g. "Address already in use", "Cannot assign requested address" = the Tailscale address is missing: `tailscale status`) |
| Users cannot reach the wiki | their PC: Tailscale running and logged in to the SAME tailnet? `tailscale ping internal`; the server: `tailscale status`, key expiry (section 3) |
| The server's Tailscale address changed (machine re-added) | `bash $SRC/deployment/setup_tailscale.sh` again - it replaces the old address |
| Login says "Too many failed logins" | wait 15 minutes, or `./stopNginX.sh` + `./startNginXBackground.sh` |
