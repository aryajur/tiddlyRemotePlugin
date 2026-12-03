#!/bin/bash
# Back up the wiki database (all users, groups, tiddlers, requests, audit log).
# Run by cron every night (config/crontab.conf) and by hand any time:
#     tools/backup_db.sh                 -> <install folder>/backups/tiddlywiki_YYYYMMDD_HHMM.dump
# Keeps the newest backups for BACKUP_KEEP_DAYS days (.env, default 14).
#
# Restore (stop the server first; this REPLACES the database content):
#     set -a; source .env; set +a
#     PGPASSWORD="$DB_PASSWORD" pg_restore -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" \
#         -d "$DB_NAME" --clean --if-exists ../backups/tiddlywiki_YYYYMMDD_HHMM.dump
# (written as one line in deployment/README.md)

cd "$(dirname "${BASH_SOURCE[0]}")/.." || { echo "Error: cannot cd to the server folder"; exit 1; }
if [ ! -f .env ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') [ERROR] .env not found in $(pwd)"
    exit 1
fi
set -a
source <(sed 's/\r$//' .env)
set +a

BACKUP_DIR="$(cd .. && pwd)/backups"
KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
FILE="$BACKUP_DIR/${DB_NAME:-tiddlywiki}_$(date +%Y%m%d_%H%M).dump"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

# -Fc: compressed, restorable with pg_restore (also single tables)
if PGPASSWORD="$DB_PASSWORD" pg_dump -h "${DB_HOST:-127.0.0.1}" -p "${DB_PORT:-5432}" \
        -U "${DB_USER:-tiddlywiki}" -Fc -f "$FILE" "${DB_NAME:-tiddlywiki}"; then
    chmod 600 "$FILE"
    echo "$(date '+%Y-%m-%d %H:%M:%S') [OK] $FILE ($(du -h "$FILE" | cut -f1))"
else
    rm -f "$FILE"
    echo "$(date '+%Y-%m-%d %H:%M:%S') [ERROR] pg_dump failed - no backup made"
    exit 1
fi

# Remove old backups (only our own files)
find "$BACKUP_DIR" -maxdepth 1 -name "${DB_NAME:-tiddlywiki}_*.dump" -type f -mtime +"$KEEP_DAYS" -delete
