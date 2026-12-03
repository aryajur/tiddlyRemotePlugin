# Deploying the wiki server (OpenResty + PostgreSQL) on a Linux server

House deployment scripts (MuhoortLLM `deployment/`), adapted for this server and made
**safe for a server shared with other services**:

| | What the scripts do | What they never do |
|---|---|---|
| Account | run as your normal login user; `sudo` only for apt, opm, `/etc/logrotate.d/tiddlywiki` | run nginx as root |
| Network | nginx listens on `127.0.0.1:<port>` (default 8080) only | open port 80/443, listen on a public address |
| OpenResty | build it into `/usr/local/openresty` if missing; if present: reuse it, add missing Lua libraries | rebuild or change an existing OpenResty |
| PostgreSQL | create the role `tiddlywiki` and its database `tiddlywiki` | change `pg_hba.conf`, other roles or databases; store the admin password |
| cron | ADD the wiki's lines to your crontab (between marker lines) | replace your crontab or root's |
| logs | `/etc/logrotate.d/tiddlywiki` (own file) | touch `/etc/logrotate.d/openresty` |

Layout on the server (install folder default `~/tiddlyWiki`):
```
~/tiddlyWiki-src/            the copied source (openresty-server), used to deploy / update
~/tiddlyWiki/backend/        the running server (.env with the database password, mode 600)
~/tiddlyWiki/backend/logs/   error.log, access.log, nginx_start.log, backup.log
~/tiddlyWiki/backups/        nightly database backups (14 days)
~/tiddlyWiki/backend.backup.YYYYMMDD_HHMMSS/   server files before each deploy/update
~/tiddlyWiki/deployment.log  what the scripts did
```

## 1. First deployment

**You need:** an SSH login with sudo rights on the server, and the PostgreSQL admin login
(a superuser such as `postgres`). The server must be able to reach openresty.org and opm
(only if OpenResty is not installed yet) and the Ubuntu package mirror.

**On your PC** (Git Bash, project root) - pack the server folder WITHOUT your development
`.env` and logs, and copy it to the server:
```bash
tar --exclude=.env --exclude=logs --exclude='*_temp' -czf tiddly-server.tgz -C openresty-server .
scp tiddly-server.tgz <user>@internal.muhoort.com:~/
```

**On the server** (`ssh <user>@internal.muhoort.com`):
```bash
rm -rf ~/tiddlyWiki-src && mkdir ~/tiddlyWiki-src && tar -xzf ~/tiddly-server.tgz -C ~/tiddlyWiki-src
sed -i 's/\r$//' ~/tiddlyWiki-src/deployment/*.sh
bash ~/tiddlyWiki-src/deployment/deploy_server.sh
```
(The `sed` line removes Windows line endings from the scripts, in case git added them.)

The script asks: install folder (Enter = `~/tiddlyWiki`), port (Enter = 8080; it refuses a
port already in use), server name (Enter = internal.muhoort.com), PostgreSQL host/port
(Enter, Enter), the PostgreSQL admin user and password, and at the end the first
administrator's username and password. It then shows a summary; every line must start
with `ok`. Running it again is safe (keeps `.env`, database, users).

## 2. Using it before Tailscale (SSH tunnel)

The server answers only on the server itself. From your PC (Git Bash, keep it open):
```bash
ssh -L 8080:127.0.0.1:8080 <user>@internal.muhoort.com
```
Then on your PC: admin panel `http://localhost:8080/admin`, and in the wiki
(backstage -> remote storage) Server URL `http://localhost:8080`.
Step 14b (Tailscale) makes it reachable for the users without the tunnel.

## 3. Daily operation (on the server, `cd ~/tiddlyWiki/backend`)

| Task | Command |
|---|---|
| Is it running? | `curl -s http://127.0.0.1:8080/health` |
| Stop / start | `./stopNginX.sh` / `./startNginXBackground.sh` (also started automatically at boot by cron) |
| Errors | `tail -n 50 logs/error.log` |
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

## 4. Updating to a new version

Pack and copy as in section 1 (same `tar` / `scp` / unpack / `sed` lines), then:
```bash
bash ~/tiddlyWiki-src/deployment/update_server.sh
```
It backs up the database and the current server files, stops the server, copies the new
files (`.env` and logs kept), runs new migrations, starts it and checks `/health`.

## 5. Rollback

```bash
cd ~/tiddlyWiki && backend/stopNginX.sh
mv backend backend.failed && cp -a backend.backup.<YYYYMMDD_HHMMSS> backend
backend/startNginXBackground.sh
```
If the update had run a new migration, also restore the database backup made just before
it (section 3; the update printed the file name).

## 6. Settings that matter on the server (`~/tiddlyWiki/backend/.env`)

| Setting | Meaning |
|---|---|
| `NGINX_LISTEN` | where nginx listens: `127.0.0.1:8080`; several separated by COMMAS (step 14b adds the Tailscale address). A bare port or `0.0.0.0` is refused. After a change: `bash ~/tiddlyWiki-src/deployment/copy_repository.sh`, then `./stopNginX.sh` and `./startNginXBackground.sh` |
| `DB_*` | the database login written by deploy_server.sh |
| `BACKUP_KEEP_DAYS` | days the nightly backups are kept |
| everything else | as in development (see the server README) |

A changed `.env` needs stop + start (a reload does not re-read it).

## 7. Removing everything again

```bash
~/tiddlyWiki/backend/stopNginX.sh
bash ~/tiddlyWiki-src/deployment/install_crontab.sh --remove
sudo rm /etc/logrotate.d/tiddlywiki
sudo -u postgres psql -c "DROP DATABASE tiddlywiki" -c "DROP ROLE tiddlywiki"
rm -rf ~/tiddlyWiki ~/tiddlyWiki-src ~/tiddly-server.tgz
```
OpenResty (`/usr/local/openresty`) is left installed - other services may use it.

## 8. Problems

| Message | Cause / fix |
|---|---|
| `$'\r': command not found` | Windows line endings: the `sed -i 's/\r$//' ...` line of section 1 |
| `Port 8080 is already used` | another program uses it: choose another port (e.g. 8081); the tunnel then uses that port |
| `Cannot log in to PostgreSQL as admin` | wrong admin password; or ask the server admin to run `deploy_server.sh` step 4 with you |
| `The new role cannot log in over 127.0.0.1` | `pg_hba.conf` allows no password logins over TCP; the server admin adds `host all all 127.0.0.1/32 scram-sha-256` (the script never changes it) |
| `Migrations failed` | `~/tiddlyWiki/migrate.log`; "Database already exists" = a database `tiddlywiki` exists that was not made by these migrations |
| `The server did not start` | `~/tiddlyWiki/backend/logs/nginx_start.log` and `logs/error.log` (e.g. "Address already in use") |
| Login says "Too many failed logins" | wait 15 minutes, or `./stopNginX.sh` + `./startNginXBackground.sh` |
