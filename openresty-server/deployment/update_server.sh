#!/bin/bash
# Update an installed server to new code (after deploy_server.sh was run once).
# Copy the NEW source folder to the server first (see deployment/README.md), then:
#     bash ~/tiddlyWiki-src/deployment/update_server.sh
#     (option --new-wiki-base: also replace the server's html/wiki/base.html, see below)
#
# Steps: database backup -> copy of the current server files -> stop -> copy the new
# files (.env, logs and html/wiki/base.html kept) -> migrations -> start -> health check.
# html/wiki/base.html is the wiki every user downloads and upgrades from. Plugins are added
# to it on the server, so the server's file is the master and an update never replaces it.
# Rollback: see "Rollback" in deployment/README.md (the backup paths are printed at the end).

COPY_OPTIONS=()
for a in "$@"; do
    case "$a" in
        --new-wiki-base) COPY_OPTIONS+=("$a") ;;
        *) echo "Unknown option: $a"; echo "Usage: $0 [--new-wiki-base]"; exit 1 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(dirname "$SCRIPT_DIR")"
export TIDDLY_ROOT="${TIDDLY_ROOT:-$HOME/tiddlyWiki}"
TARGET_BACKEND="$TIDDLY_ROOT/backend"
export DEPLOY_LOG_FILE="$TIDDLY_ROOT/deployment.log"
export PATH="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin:$PATH"

say() { echo "$1"; echo "$(date '+%Y-%m-%d %H:%M:%S') [UPDATE] $1" >> "$DEPLOY_LOG_FILE"; }
die() { say "[ERROR] $1"; exit 1; }

[ "$EUID" -eq 0 ] && { echo "[ERROR] Run as your normal user, not root."; exit 1; }
[ -f "$TARGET_BACKEND/.env" ] || die "No installed server in $TARGET_BACKEND (run deploy_server.sh first, or set TIDDLY_ROOT)"
case "$SOURCE_ROOT/" in "$TARGET_BACKEND/"*) die "Run this from the NEW source folder, not from $TARGET_BACKEND" ;; esac

set -a; source <(sed 's/\r$//' "$TARGET_BACKEND/.env"); set +a
PORT="$(echo "${NGINX_LISTEN:-127.0.0.1:8080}" | tr ',' ' ' | tr ' ' '\n' | grep '^127\.0\.0\.1:' | head -1 | cut -d: -f2)"

say "=== update $(date '+%Y-%m-%d %H:%M:%S'): $SOURCE_ROOT -> $TARGET_BACKEND ==="
OLD_VERSION="$(grep -o '_VERSION = "[^"]*"' "$TARGET_BACKEND/globals.lua" 2>/dev/null)"
NEW_VERSION="$(grep -o '_VERSION = "[^"]*"' "$SOURCE_ROOT/globals.lua" 2>/dev/null)"
say "Installed: $OLD_VERSION   New: $NEW_VERSION"
read -r -p "Update now? The wiki is unavailable for a few seconds. (y/N): " R
[[ "$R" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

# 1. Backups
"$TARGET_BACKEND/tools/backup_db.sh" | tee -a "$TARGET_BACKEND/logs/backup.log" | grep -q "\[OK\]" || die "Database backup failed - nothing changed"
DB_BACKUP="$(ls -t "$TIDDLY_ROOT/backups/"*.dump | head -1)"
FILES_BACKUP="$TIDDLY_ROOT/backend.backup.$(date +%Y%m%d_%H%M%S)"
cp -a "$TARGET_BACKEND" "$FILES_BACKUP" || die "Copying the current server files failed - nothing changed"
say "[OK] Backups: $DB_BACKUP  and  $FILES_BACKUP"

# 2. Stop, copy, migrate, start
WAS_RUNNING=false
if [ -f "$TARGET_BACKEND/logs/nginx.pid" ] && ps -p "$(cat "$TARGET_BACKEND/logs/nginx.pid")" -o comm= 2>/dev/null | grep -q nginx; then
    WAS_RUNNING=true
    "$TARGET_BACKEND/stopNginX.sh" >/dev/null
fi
bash "$SCRIPT_DIR/copy_repository.sh" "${COPY_OPTIONS[@]}" || die "Copy failed. Rollback: see deployment/README.md (files backup: $FILES_BACKUP)"
"$TARGET_BACKEND/models/postgresql/migrate.sh" > "$TIDDLY_ROOT/migrate.log" 2>&1
grep -q "All Done" "$TIDDLY_ROOT/migrate.log" || { tail -n 20 "$TIDDLY_ROOT/migrate.log"; die "Migrations failed (server NOT started). Rollback: deployment/README.md - database backup $DB_BACKUP, files $FILES_BACKUP"; }
say "[OK] Migrations: $(grep -o 'migration number [0-9]*' "$TIDDLY_ROOT/migrate.log" | tail -1 | grep -o '[0-9]*$' || true) (empty = nothing new)"
bash "$SCRIPT_DIR/install_crontab.sh" >/dev/null || say "[WARN] cron jobs not updated"

"$TARGET_BACKEND/startNginXBackground.sh" || die "Server did not start - see $TARGET_BACKEND/logs/error.log. Rollback: deployment/README.md"
sleep 1
curl -s "http://127.0.0.1:$PORT/health" | grep -q '"database":"ok"' || die "Health check failed on 127.0.0.1:$PORT - see $TARGET_BACKEND/logs/error.log"
say "[OK] Updated and running ($NEW_VERSION). Backups: $DB_BACKUP , $FILES_BACKUP"
$WAS_RUNNING || say "(It was not running before the update; it is now.)"
