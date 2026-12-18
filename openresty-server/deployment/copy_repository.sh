#!/bin/bash
# Copy the server files to the install folder and prepare nginx.conf for production.
# House copy_repository.sh (MuhoortLLM), adapted. Called by deploy_server.sh and
# update_server.sh; can be run on its own (as your normal user, not root):
#
#     deployment/copy_repository.sh               copy + production nginx.conf
#     deployment/copy_repository.sh --keep-nginx  copy, keep the installed nginx.conf as it is
#     deployment/copy_repository.sh --new-wiki-base  copy, and take html/wiki/base.html from the
#                                                 new code (normally the server's own is kept)
#     deployment/copy_repository.sh --config-only no copy: only rewrite the installed nginx.conf
#                                                 from .env (after changing NGINX_LISTEN; then
#                                                 restart the server)
#
# Environment: TIDDLY_ROOT = install folder (default ~/tiddlyWiki); the server goes to
# $TIDDLY_ROOT/backend.
#
# KEPT in the install folder (never overwritten or deleted): .env, logs/, nginx *_temp/
# folders, html/wiki/base.html (the wiki every user gets: plugins are added to it on the
# server); with --keep-nginx also conf/nginx.conf.
#
# nginx.conf for production (from the settings in the installed .env):
#   listen       NGINX_LISTEN - ADDRESS:PORT, several separated by COMMAS (no spaces), e.g.
#                "127.0.0.1:8080" or, with Tailscale (step 14b), "127.0.0.1:8080,100.101.102.103:8080".
#                A bare port or 0.0.0.0 is REFUSED: it would open the wiki to the whole internet.
#   server_name  SUBDOMAIN.DOMAIN
#   user         the account running this script (nginx runs as this user, never root)
#   lua_code_cache on (Lua files are read once - faster; a changed .lua needs a restart)
#   error_log    level info (development: debug)

KEEP_NGINX=false
CONFIG_ONLY=false
NEW_WIKI_BASE=false
for a in "$@"; do
    case "$a" in
        --keep-nginx) KEEP_NGINX=true ;;
        --config-only) CONFIG_ONLY=true ;;
        --new-wiki-base) NEW_WIKI_BASE=true ;;
        *) echo "Unknown option: $a"; echo "Usage: $0 [--keep-nginx | --config-only] [--new-wiki-base]"; exit 1 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(dirname "$SCRIPT_DIR")"
TIDDLY_ROOT="${TIDDLY_ROOT:-$HOME/tiddlyWiki}"
TARGET_BACKEND="$TIDDLY_ROOT/backend"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-}"
_log() { echo -e "$1$2${NC}"; [ -n "$DEPLOY_LOG_FILE" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') [COPY] $2" >> "$DEPLOY_LOG_FILE"; return 0; }
log_info()    { _log "$BLUE"   "[INFO] $1"; }
log_success() { _log "$GREEN"  "[SUCCESS] $1"; }
log_warn()    { _log "$YELLOW" "[WARN] $1"; }
log_error()   { _log "$RED"    "[ERROR] $1"; }

if [ "$EUID" -eq 0 ]; then
    log_error "Do not run this as root: the files must belong to the user that runs the server."
    exit 1
fi
if $CONFIG_ONLY && $KEEP_NGINX; then
    log_error "--config-only and --keep-nginx exclude each other"
    exit 1
fi
if ! $CONFIG_ONLY && [ "$SOURCE_ROOT" = "$TARGET_BACKEND" ]; then
    log_error "Source and install folder are the same ($SOURCE_ROOT). Run the scripts from the"
    log_error "copied source folder (e.g. ~/tiddlyWiki-src/openresty-server), not from backend/."
    exit 1
fi
if ! command -v rsync >/dev/null 2>&1; then
    log_error "rsync is missing: sudo apt-get install -y rsync"
    exit 1
fi

#############################################################################
# Production settings - checked BEFORE anything is copied, so a wrong value
# never leaves a half-done installation
#############################################################################
NGINX_LISTEN="127.0.0.1:8080"
DOMAIN="localhost"; SUBDOMAIN="wiki"
if [ -f "$TARGET_BACKEND/.env" ] && ! $KEEP_NGINX; then
    if grep -qE '^NGINX_LISTEN=[^"'"'"']*[[:space:]][^[:space:]]' "$TARGET_BACKEND/.env"; then
        log_error "NGINX_LISTEN in .env contains a space. Separate several addresses with a COMMA:"
        log_error "    NGINX_LISTEN=127.0.0.1:8080,100.101.102.103:8080"
        exit 1
    fi
    set -a
    source <(sed 's/\r$//' "$TARGET_BACKEND/.env")
    set +a
    NGINX_LISTEN="${NGINX_LISTEN:-127.0.0.1:8080}"
elif ! $KEEP_NGINX; then
    log_warn "No .env yet in $TARGET_BACKEND - using listen 127.0.0.1:8080"
fi

LISTEN_LINES=""
$KEEP_NGINX && NGINX_LISTEN=""
for addr in $(echo "$NGINX_LISTEN" | tr ',' ' '); do
    if ! [[ "$addr" =~ ^(\[[0-9a-fA-F:]+\]|[0-9]{1,3}(\.[0-9]{1,3}){3}):[0-9]{1,5}$ ]]; then
        log_error "NGINX_LISTEN: '$addr' is not ADDRESS:PORT (e.g. 127.0.0.1:8080)."
        log_error "A bare port would listen on ALL addresses - the wiki would be open to the internet."
        exit 1
    fi
    if [[ "$addr" == 0.0.0.0:* ]] || [[ "$addr" == "[::]:"* ]]; then
        log_error "NGINX_LISTEN: '$addr' means every address - the wiki would be open to the internet. Refused."
        exit 1
    fi
    LISTEN_LINES="${LISTEN_LINES}        listen ${addr};\n"
done
if [ -z "$LISTEN_LINES" ] && ! $KEEP_NGINX; then
    log_error "NGINX_LISTEN is empty"
    exit 1
fi
#############################################################################
# Copy
#############################################################################
if $CONFIG_ONLY; then
    [ -f "$TARGET_BACKEND/conf/nginx.conf" ] || { log_error "No installed $TARGET_BACKEND/conf/nginx.conf"; exit 1; }
    log_info "--config-only: no files copied, only nginx.conf is rewritten"
else
log_info "Copying the server: $SOURCE_ROOT -> $TARGET_BACKEND"
mkdir -p "$TARGET_BACKEND"
EXCLUDES=(--exclude='.git' --exclude='/.env' --exclude='/logs/' --exclude='/*_temp/')
if $KEEP_NGINX && [ -f "$TARGET_BACKEND/conf/nginx.conf" ]; then
    EXCLUDES+=(--exclude='/conf/nginx.conf')
    log_info "--keep-nginx: the installed conf/nginx.conf is kept"
fi
# The server's own wiki file for new users is never rolled back by an update
WIKI_BASE="html/wiki/base.html"
if [ -s "$TARGET_BACKEND/$WIKI_BASE" ] && ! $NEW_WIKI_BASE; then
    EXCLUDES+=(--exclude="/$WIKI_BASE")
    if cmp -s "$SOURCE_ROOT/$WIKI_BASE" "$TARGET_BACKEND/$WIKI_BASE"; then
        log_info "$WIKI_BASE: the server's file and the new code's are the same"
    else
        log_info "$WIKI_BASE: the server's own file is KEPT (it differs from the one in the new code;"
        log_info "to take the new code's instead: option --new-wiki-base)"
    fi
fi
# --delete: files removed from the project are removed here too (excluded ones are kept)
if ! rsync -a --delete "${EXCLUDES[@]}" "$SOURCE_ROOT"/ "$TARGET_BACKEND"/; then
    log_error "Copy failed"
    exit 1
fi

# Windows line endings break shell scripts ("$'\r': command not found")
find "$TARGET_BACKEND" -type f \( -name '*.sh' -o -name '*.lua' -o -name '*.conf' -o -name '.env' -o -name '.env.example' \) \
    -not -path '*/logs/*' -exec sed -i 's/\r$//' {} +
find "$TARGET_BACKEND" -name '*.sh' -type f -exec chmod +x {} +
mkdir -p "$TARGET_BACKEND/logs"
log_success "Files copied"
fi

if $KEEP_NGINX; then
    exit 0
fi

#############################################################################
# Production nginx.conf
#############################################################################
CONF="$TARGET_BACKEND/conf/nginx.conf"
if ! grep -q "# LISTEN-BEGIN" "$CONF" || ! grep -q "# LISTEN-END" "$CONF"; then
    log_error "conf/nginx.conf has no LISTEN-BEGIN / LISTEN-END marker lines - cannot set the address"
    exit 1
fi

SERVER_NAME="${SUBDOMAIN:+${SUBDOMAIN}.}${DOMAIN:-localhost}"
WORKER_USER="$(whoami)"
TMP_CONF="$(mktemp)"
awk -v lines="$LISTEN_LINES" '
    /# LISTEN-BEGIN/ { print; printf "%s", lines; skip = 1; next }
    /# LISTEN-END/   { skip = 0 }
    !skip            { print }
' "$CONF" | sed -e "s/^user [^;]*;/user $WORKER_USER;/" \
                -e "s/^\([[:space:]]*\)server_name [^;]*;/\1server_name $SERVER_NAME;/" \
                -e "s/^\([[:space:]]*\)lua_code_cache off;/\1lua_code_cache on;/" \
                -e "s|^error_log logs/error.log debug;|error_log logs/error.log info;|" > "$TMP_CONF"
cat "$TMP_CONF" > "$CONF"
rm -f "$TMP_CONF"

log_success "nginx.conf: listen $(echo "$NGINX_LISTEN" | tr ',' ' '), server_name $SERVER_NAME, user $WORKER_USER, code cache on"
