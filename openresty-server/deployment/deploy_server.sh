#!/bin/bash
# First deployment of the TiddlyWiki remote storage server on a Linux server (Ubuntu/Debian).
# House deploy_server.sh (MuhoortLLM), adapted - and made SAFE FOR A SHARED SERVER:
#   - runs as your normal user (sudo is asked only for apt, opm and the logrotate file)
#   - nginx runs as that user on 127.0.0.1:<port> (default 8080): no port 80, no root,
#     not reachable from the internet; part 10 (optional) adds the Tailscale address, so
#     only members of your tailnet can reach it (deployment/setup_tailscale.sh)
#   - PostgreSQL: only a new role + database "tiddlywiki" are created; pg_hba.conf and the
#     other databases are NOT touched; the PostgreSQL admin password is used once, not stored
#   - OpenResty already installed (another service): reused, only missing libraries added
#   - cron: the wiki's lines are ADDED to your crontab; logrotate: its own file
#
# Usage (on the server, from the unpacked source - see deployment/README.md):
#     bash <source>/openresty-server/deployment/deploy_server.sh     (GitHub zip)
#     bash ~/tiddlyWiki-src/deployment/deploy_server.sh              (tar from a dev PC)
# Asks: install folder, port, server name, PostgreSQL admin login, first administrator,
# and whether to set up Tailscale access.
# Running it again is safe: existing .env, database and users are kept.
# Later updates: deployment/update_server.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(dirname "$SCRIPT_DIR")"
OPENRESTY_PATHS="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin"
export PATH="$OPENRESTY_PATHS:$PATH"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
LOG_FILE=""
SUMMARY=""
_log() { echo -e "$1$2${NC}"; [ -n "$LOG_FILE" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') $2" >> "$LOG_FILE"; return 0; }
log_info()    { _log "$BLUE"   "[INFO] $1"; }
log_success() { _log "$GREEN"  "[SUCCESS] $1"; SUMMARY="$SUMMARY\n  ok  $1"; }
log_warn()    { _log "$YELLOW" "[WARN] $1"; SUMMARY="$SUMMARY\n  !   $1"; }
log_error()   { _log "$RED"    "[ERROR] $1"; }
log_step()    { echo; echo "=================================================================="; echo "  $1"; echo "=================================================================="; }
die()         { log_error "$1"; echo "Log: $LOG_FILE"; exit 1; }
ask()         { local p="$1" d="$2" v; read -r -p "$p [$d]: " v; echo "${v:-$d}"; }

#############################################################################
log_step "TIDDLYWIKI SERVER DEPLOYMENT"
#############################################################################
if [ "$EUID" -eq 0 ]; then
    echo -e "${RED}[ERROR] Do not run this as root (or with sudo). Run it as your normal user:${NC}"
    echo "        bash $0"
    exit 1
fi
echo "Source: $SOURCE_ROOT"
echo "User:   $(whoami)"
echo

INSTALL_INPUT="$(ask "Install folder" "$HOME/tiddlyWiki")"
TIDDLY_ROOT="${INSTALL_INPUT/#\~/$HOME}"
TARGET_BACKEND="$TIDDLY_ROOT/backend"
export TIDDLY_ROOT
case "$SOURCE_ROOT/" in
    "$TARGET_BACKEND/"*) echo -e "${RED}[ERROR] Run this from the copied source folder, not from $TARGET_BACKEND${NC}"; exit 1 ;;
esac
mkdir -p "$TIDDLY_ROOT" || exit 1
LOG_FILE="$TIDDLY_ROOT/deployment.log"
export DEPLOY_LOG_FILE="$LOG_FILE"
echo "=== deployment $(date '+%Y-%m-%d %H:%M:%S') from $SOURCE_ROOT ===" >> "$LOG_FILE"
log_info "Install folder: $TIDDLY_ROOT (server in $TARGET_BACKEND)"

EXISTING_ENV=false
[ -f "$TARGET_BACKEND/.env" ] && EXISTING_ENV=true

#############################################################################
log_step "1/10  SYSTEM TOOLS"
#############################################################################
if [ -z "$DEPLOY_SKIP_SYSTEM" ]; then
    log_info "sudo is needed for apt, opm and the logrotate file - enter YOUR password if asked"
    sudo -v || die "sudo is not available for $(whoami)"
fi
MISSING=()
command -v rsync     >/dev/null 2>&1 || MISSING+=(rsync)
command -v curl      >/dev/null 2>&1 || MISSING+=(curl)
command -v wget      >/dev/null 2>&1 || MISSING+=(wget)
command -v psql      >/dev/null 2>&1 || MISSING+=(postgresql-client)
command -v pg_dump   >/dev/null 2>&1 || MISSING+=(postgresql-client)
command -v logrotate >/dev/null 2>&1 || MISSING+=(logrotate)
command -v crontab   >/dev/null 2>&1 || MISSING+=(cron)
MISSING=($(printf '%s\n' "${MISSING[@]}" | sort -u))
if [ ${#MISSING[@]} -gt 0 ]; then
    [ -n "$DEPLOY_SKIP_SYSTEM" ] && die "missing tools: ${MISSING[*]}"
    log_info "Installing: ${MISSING[*]}"
    sudo apt-get update && sudo apt-get install -y "${MISSING[@]}" || die "apt-get install failed"
fi
log_success "System tools present (rsync, curl, psql, pg_dump, logrotate, cron)"

#############################################################################
log_step "2/10  OPENRESTY"
#############################################################################
if [ -n "$DEPLOY_SKIP_OPENRESTY" ]; then
    log_info "DEPLOY_SKIP_OPENRESTY set - not checked"
elif [ -x /usr/local/openresty/bin/openresty ]; then
    log_success "OpenResty already installed: $(/usr/local/openresty/bin/openresty -v 2>&1 | sed 's/.*openresty\///') - reused, not rebuilt"
    bash "$SCRIPT_DIR/install_openresty.sh" --libs || die "Lua libraries could not be installed"
else
    bash "$SCRIPT_DIR/install_openresty.sh" || die "OpenResty installation failed"
fi
command -v resty >/dev/null 2>&1 || die "resty not found in /usr/local/openresty/bin"

#############################################################################
log_step "3/10  SETTINGS"
#############################################################################
if $EXISTING_ENV; then
    log_info "Existing $TARGET_BACKEND/.env kept (database, port, names as before)"
    set -a; source <(sed 's/\r$//' "$TARGET_BACKEND/.env"); set +a
    NGINX_LISTEN="${NGINX_LISTEN:-127.0.0.1:8080}"
    DB_HOST="${DB_HOST:-127.0.0.1}"; DB_PORT="${DB_PORT:-5432}"
    DB_NAME="${DB_NAME:-tiddlywiki}"; DB_USER="${DB_USER:-tiddlywiki}"
    # the 127.0.0.1 entry is the one this script checks
    PORT="$(echo "$NGINX_LISTEN" | tr ',' ' ' | tr ' ' '\n' | grep '^127\.0\.0\.1:' | head -1 | cut -d: -f2)"
    [ -n "$PORT" ] || die "NGINX_LISTEN in .env has no 127.0.0.1:<port> entry (needed for the checks and the SSH tunnel)"
else
    while true; do
        PORT="$(ask "Port for the wiki server (only on 127.0.0.1 for now)" "8080")"
        if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1024 ] || [ "$PORT" -gt 65535 ]; then
            echo "  Use a number from 1024 to 65535."; continue
        fi
        if ss -ltn 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$PORT\$"; then
            echo "  Port $PORT is already used by another program on this server - choose another."; continue
        fi
        break
    done
    NGINX_LISTEN="127.0.0.1:$PORT"
    SERVER_NAME="$(ask "Server name (only used in log lines; the address users open is set up in the Tailscale part below)" "internal.muhoort.com")"
    SERVER_NAME="$(echo "$SERVER_NAME" | sed 's|^https\?://||; s|/.*||')"
    if [[ "$SERVER_NAME" == *.*.* ]]; then
        SUBDOMAIN="${SERVER_NAME%%.*}"; DOMAIN="${SERVER_NAME#*.}"
    else
        SUBDOMAIN=""; DOMAIN="$SERVER_NAME"
    fi
    DB_HOST="$(ask "PostgreSQL host" "127.0.0.1")"
    DB_PORT="$(ask "PostgreSQL port" "5432")"
    DB_NAME="${DB_NAME:-tiddlywiki}"
    DB_USER="${DB_USER:-tiddlywiki}"
fi
log_success "Listen $NGINX_LISTEN, database $DB_USER@$DB_HOST:$DB_PORT/$DB_NAME"

#############################################################################
log_step "4/10  POSTGRESQL"
#############################################################################
if command -v pg_isready >/dev/null 2>&1; then
    pg_isready -h "$DB_HOST" -p "$DB_PORT" >/dev/null 2>&1 || die "PostgreSQL does not answer on $DB_HOST:$DB_PORT (is it running? sudo systemctl status postgresql)"
fi

if $EXISTING_ENV; then
    PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres -tAc "SELECT 1" >/dev/null 2>&1 \
        || die "The database login in .env ($DB_USER) does not work - fix DB_PASSWORD in $TARGET_BACKEND/.env"
    log_success "Database login from .env works"
else
    echo
    echo "The PostgreSQL ADMIN login (the 'postgres' id and password you received) is used ONCE,"
    echo "to create the role '$DB_USER' with its own new password. It is not stored anywhere."
    PG_ADMIN="$(ask "PostgreSQL admin user" "postgres")"
    read -r -s -p "Password of $PG_ADMIN: " PG_ADMIN_PW; echo
    pgadmin() { PGPASSWORD="$PG_ADMIN_PW" psql -h "$DB_HOST" -p "$DB_PORT" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -tA "$@"; }
    if ! pgadmin -c "SELECT 1" >/dev/null 2>&1; then
        if [ "$DB_HOST" = "127.0.0.1" ] || [ "$DB_HOST" = "localhost" ]; then
            log_warn "Password login as $PG_ADMIN failed - trying 'sudo -u postgres psql' (local admin access)"
            # (cd /tmp: the postgres account may not enter your home folder - avoids a harmless warning)
            pgadmin() { (cd /tmp && sudo -u postgres psql -p "$DB_PORT" -d postgres -v ON_ERROR_STOP=1 -tA "$@"); }
            pgadmin -c "SELECT 1" >/dev/null 2>&1 || die "Cannot log in to PostgreSQL as admin (password wrong, and sudo -u postgres failed)"
        else
            die "Cannot log in to PostgreSQL as $PG_ADMIN at $DB_HOST:$DB_PORT - check the password"
        fi
    fi
    log_success "PostgreSQL admin login works"

    DB_PASSWORD="$(openssl rand -hex 24)"
    if [ "$(pgadmin -c "SELECT 1 FROM pg_roles WHERE rolname = '$DB_USER'")" = "1" ]; then
        log_warn "Role $DB_USER already exists"
        read -r -p "Give it a NEW password (needed - this script does not know the old one)? (y/N): " R
        [[ "$R" =~ ^[Yy]$ ]] || die "Stopped. Either allow the new password, or create $TARGET_BACKEND/.env by hand from .env.example with the role's password and run again."
        pgadmin -c "ALTER ROLE \"$DB_USER\" WITH LOGIN CREATEDB PASSWORD '$DB_PASSWORD'" >/dev/null || die "ALTER ROLE failed - the admin login must be a PostgreSQL superuser (or have CREATEROLE)"
        log_success "Role $DB_USER: new password set"
    else
        pgadmin -c "CREATE ROLE \"$DB_USER\" LOGIN CREATEDB PASSWORD '$DB_PASSWORD'" >/dev/null || die "CREATE ROLE failed - the admin login must be a PostgreSQL superuser (or have CREATEROLE)"
        log_success "Role $DB_USER created (may create its own database)"
    fi
    unset PG_ADMIN_PW
    PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres -tAc "SELECT 1" >/dev/null 2>&1 \
        || die "The new role cannot log in over $DB_HOST:$DB_PORT with a password. pg_hba.conf needs a line like: host all all 127.0.0.1/32 scram-sha-256 (ask the server admin; this script does not change it)"
    log_success "Role $DB_USER can log in"
fi

#############################################################################
log_step "5/10  FILES"
#############################################################################
if [ -d "$TARGET_BACKEND" ] && [ -f "$TARGET_BACKEND/root.lua" ]; then
    BACKUP="$TIDDLY_ROOT/backend.backup.$(date +%Y%m%d_%H%M%S)"
    cp -a "$TARGET_BACKEND" "$BACKUP" && log_success "Previous server files copied to $BACKUP"
fi
mkdir -p "$TARGET_BACKEND"
if ! $EXISTING_ENV; then
    sed -e "s|^DOMAIN=.*|DOMAIN=$DOMAIN|" \
        -e "s|^SUBDOMAIN=.*|SUBDOMAIN=$SUBDOMAIN|" \
        -e "s|^DB_HOST=.*|DB_HOST=$DB_HOST|" \
        -e "s|^DB_PORT=.*|DB_PORT=$DB_PORT|" \
        -e "s|^DB_NAME=.*|DB_NAME=$DB_NAME|" \
        -e "s|^DB_USER=.*|DB_USER=$DB_USER|" \
        -e "s|^DB_PASSWORD=.*|DB_PASSWORD=$DB_PASSWORD|" \
        -e "s|^NGINX_LISTEN=.*|NGINX_LISTEN=$NGINX_LISTEN|" \
        "$SOURCE_ROOT/.env.example" | sed 's/\r$//' > "$TARGET_BACKEND/.env"
    log_success ".env written ($TARGET_BACKEND/.env)"
fi
chmod 600 "$TARGET_BACKEND/.env"   # holds the database password: only this user may read it
bash "$SCRIPT_DIR/copy_repository.sh" || die "Copying the server files failed"
log_success "Server files in $TARGET_BACKEND"

#############################################################################
log_step "6/10  DATABASE TABLES (migrations)"
#############################################################################
"$TARGET_BACKEND/models/postgresql/migrate.sh" > "$TIDDLY_ROOT/migrate.log" 2>&1
if grep -q "All Done" "$TIDDLY_ROOT/migrate.log"; then
    LAST="$(grep -o 'migration number [0-9]*' "$TIDDLY_ROOT/migrate.log" | tail -1 | grep -o '[0-9]*$')"
    log_success "Database tables: $([ -n "$LAST" ] && echo "migrations run up to $LAST" || echo "already up to date")"
else
    tail -n 20 "$TIDDLY_ROOT/migrate.log"
    die "Migrations failed - full output: $TIDDLY_ROOT/migrate.log"
fi
if "$TARGET_BACKEND/tools/run.sh" tools/db_check.lua > "$TIDDLY_ROOT/db_check.log" 2>&1 && grep -q "ALL .* PASSED" "$TIDDLY_ROOT/db_check.log"; then
    log_success "Database check: $(grep -o 'ALL .* PASSED' "$TIDDLY_ROOT/db_check.log")"
else
    log_warn "Database check reported problems - see $TIDDLY_ROOT/db_check.log"
fi

#############################################################################
log_step "7/10  LOG ROTATION AND CRON JOBS"
#############################################################################
if [ -z "$DEPLOY_SKIP_SYSTEM" ]; then
    TMP_LR="$(mktemp)"
    sed -e "s|__BACKEND_PATH__|$TARGET_BACKEND|g" -e "s|__WORKER_USER__|$(whoami)|g" "$SCRIPT_DIR/logrotate-tiddlywiki.conf" > "$TMP_LR"
    sudo cp "$TMP_LR" /etc/logrotate.d/tiddlywiki && sudo chmod 644 /etc/logrotate.d/tiddlywiki && sudo chown root:root /etc/logrotate.d/tiddlywiki
    rm -f "$TMP_LR"
    if sudo logrotate -d /etc/logrotate.d/tiddlywiki >/dev/null 2>&1; then
        log_success "Log rotation: /etc/logrotate.d/tiddlywiki"
    else
        log_warn "logrotate reported a problem: sudo logrotate -d /etc/logrotate.d/tiddlywiki"
    fi
fi
bash "$SCRIPT_DIR/install_crontab.sh" && log_success "Cron: start at boot, nightly database backup" || log_warn "Cron jobs not installed - run deployment/install_crontab.sh"

#############################################################################
log_step "8/10  START"
#############################################################################
if [ -f "$TARGET_BACKEND/logs/nginx.pid" ] && ps -p "$(cat "$TARGET_BACKEND/logs/nginx.pid")" -o comm= 2>/dev/null | grep -q nginx; then
    log_info "Server is running - restarting it with the new files"
    "$TARGET_BACKEND/stopNginX.sh" >/dev/null
fi
"$TARGET_BACKEND/startNginXBackground.sh" || die "The server did not start - see $TARGET_BACKEND/logs/error.log"
sleep 1
HEALTH="$(curl -s "http://127.0.0.1:$PORT/health")"
echo "$HEALTH" | grep -q '"database":"ok"' || die "Health check failed: ${HEALTH:-no answer on 127.0.0.1:$PORT}"
log_success "Server runs: http://127.0.0.1:$PORT/health says database ok"

#############################################################################
log_step "9/10  FIRST ADMINISTRATOR"
#############################################################################
if echo "$HEALTH" | grep -q '"setupRequired":true'; then
    read -r -p "Create the first administrator now? (Y/n): " R
    if [[ ! "$R" =~ ^[Nn]$ ]]; then
        ADMIN_NAME="$(ask "Administrator username" "admin")"
        "$TARGET_BACKEND/tools/admin_password.sh" "$ADMIN_NAME" && log_success "Administrator $ADMIN_NAME created" \
            || log_warn "Administrator not created - later: $TARGET_BACKEND/tools/admin_password.sh <name>"
    else
        log_warn "No administrator yet: create one through the SSH tunnel (admin panel) or with tools/admin_password.sh"
    fi
else
    log_info "Users exist already - none created"
fi

#############################################################################
log_step "10/10  TAILSCALE ACCESS (optional)"
#############################################################################
echo "Users reach the wiki through Tailscale (VPN). This installs Tailscale on this server if"
echo "needed, connects it to your tailnet (you open a link once and log in with the company's"
echo "Tailscale account) and lets the wiki listen on the Tailscale address. Skip it to keep"
echo "the wiki reachable only from this server (SSH tunnel); run it later with:"
echo "    bash $SCRIPT_DIR/setup_tailscale.sh"
read -r -p "Set up Tailscale access now? (y/N): " R
if [[ "$R" =~ ^[Yy]$ ]]; then
    if bash "$SCRIPT_DIR/setup_tailscale.sh"; then
        log_success "Tailscale access ready"
    else
        log_warn "Tailscale setup did not finish - the wiki still runs on 127.0.0.1:$PORT; run setup_tailscale.sh again"
    fi
else
    log_info "Tailscale skipped"
fi
TS_LISTEN="$(sed -n 's/\r$//; s/^NGINX_LISTEN=//p' "$TARGET_BACKEND/.env" | tail -1 | tr ',' '\n' | grep '^100\.' | head -1)"

#############################################################################
log_step "DEPLOYMENT COMPLETE"
#############################################################################
echo -e "$SUMMARY"
echo
if [ -n "$TS_LISTEN" ]; then
    echo "The wiki listens on 127.0.0.1:$PORT and on the Tailscale address $TS_LISTEN:"
    echo "members of your tailnet use  http://$TS_LISTEN  (or the server's Tailscale name, see above)"
    echo "as the wiki's Server URL; the admin panel is that address + /admin."
else
    echo "The server listens ONLY on 127.0.0.1:$PORT - nobody outside this server can reach it yet."
    echo "To use it from your PC now, open an SSH tunnel (Git Bash on your PC, keep it open):"
    echo "    ssh -L $PORT:127.0.0.1:$PORT $(whoami)@<this server>"
    echo "then the admin panel is http://localhost:$PORT/admin and the wiki Server URL is http://localhost:$PORT"
fi
echo
echo "Commands (in $TARGET_BACKEND):"
echo "    ./stopNginX.sh   ./startNginXBackground.sh   tail -f logs/error.log"
echo "    tools/backup_db.sh                      backup now (nightly by cron)"
echo "    tools/admin_password.sh <name>          set a password / create an administrator"
[ -z "$TS_LISTEN" ] && echo "Tailscale later:  bash $SCRIPT_DIR/setup_tailscale.sh"
echo "Log of this deployment: $LOG_FILE"
