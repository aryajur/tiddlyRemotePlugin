#!/bin/bash
# Make the wiki server reachable through Tailscale (VPN) - and ONLY through Tailscale.
# Run on the server as your normal user, after deploy_server.sh (which offers to call it):
#     bash <source>/deployment/setup_tailscale.sh
#
# What it does:
#   1. installs Tailscale if it is missing (official installer from tailscale.com, sudo)
#   2. connects this server to your tailnet ("sudo tailscale up"; you open the printed
#      link once and log in with the company's Tailscale account) - SKIPPED if this
#      server is already in a tailnet (e.g. another service set it up): nothing is changed
#   3. adds the server's Tailscale address to NGINX_LISTEN in backend/.env, e.g.
#          NGINX_LISTEN=127.0.0.1:8080,100.101.102.103:8080
#      and rewrites nginx.conf from it (copy_repository.sh --config-only), restarts the server
#   4. checks the wiki answers on the Tailscale address and prints the Server URL for users
#
# Why this is safe: nginx listens on 127.0.0.1 and on the Tailscale address only. A
# Tailscale address (100.x.y.z) exists only inside the tailnet, so the internet cannot
# reach the wiki - no firewall change is needed, and nothing else on the server changes.
# Tailscale encrypts all traffic (WireGuard), so plain http:// is fine here.
#
# Environment: TIDDLY_ROOT (default ~/tiddlyWiki), TS_HOSTNAME (default: asked),
#              TS_AUTHKEY (optional: an auth key from the admin console instead of the link)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TIDDLY_ROOT="${TIDDLY_ROOT:-$HOME/tiddlyWiki}"
TARGET_BACKEND="$TIDDLY_ROOT/backend"
ENV_FILE="$TARGET_BACKEND/.env"
export DEPLOY_LOG_FILE="${DEPLOY_LOG_FILE:-$TIDDLY_ROOT/deployment.log}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
_log() { echo -e "$1$2${NC}"; [ -d "$TIDDLY_ROOT" ] && echo "$(date '+%Y-%m-%d %H:%M:%S') [TAILSCALE] $2" >> "$DEPLOY_LOG_FILE"; return 0; }
log_info()    { _log "$BLUE"   "[INFO] $1"; }
log_success() { _log "$GREEN"  "[SUCCESS] $1"; }
log_warn()    { _log "$YELLOW" "[WARN] $1"; }
die()         { _log "$RED"    "[ERROR] $1"; exit 1; }

[ "$EUID" -eq 0 ] && die "Run this as your normal user, not root (sudo is asked when needed)."
[ -f "$ENV_FILE" ] || die "No installed server in $TARGET_BACKEND - run deploy_server.sh first (or set TIDDLY_ROOT)."

#############################################################################
# 1. Tailscale installed?
#############################################################################
if command -v tailscale >/dev/null 2>&1; then
    log_success "Tailscale installed: $(tailscale version 2>/dev/null | head -1)"
else
    log_info "Installing Tailscale (official installer, https://tailscale.com/install.sh) ..."
    curl -fsSL https://tailscale.com/install.sh | sh || die "Tailscale installation failed"
    command -v tailscale >/dev/null 2>&1 || die "tailscale command not found after the installation"
    log_success "Tailscale installed"
fi

#############################################################################
# 2. Connected to a tailnet?
#############################################################################
if tailscale status >/dev/null 2>&1; then
    log_success "This server is already connected to a tailnet - its Tailscale settings are left as they are"
else
    TS_HOSTNAME="${TS_HOSTNAME:-}"
    if [ -z "$TS_HOSTNAME" ]; then
        read -r -p "Name of this server in Tailscale (users' Server URL uses it) [internal]: " TS_HOSTNAME
        TS_HOSTNAME="${TS_HOSTNAME:-internal}"
    fi
    if ! [[ "$TS_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
        die "Use lower-case letters, digits and '-' for the name (e.g. internal, wiki-server)"
    fi
    echo
    echo "Connecting to Tailscale. If a link is shown, open it in a browser and log in with the"
    echo "COMPANY's Tailscale account (the one the users' PCs will use too)."
    if [ -n "$TS_AUTHKEY" ]; then
        sudo tailscale up --hostname="$TS_HOSTNAME" --authkey="$TS_AUTHKEY" || die "tailscale up failed"
    else
        sudo tailscale up --hostname="$TS_HOSTNAME" || die "tailscale up failed"
    fi
    tailscale status >/dev/null 2>&1 || die "Still not connected (sudo tailscale status)"
    log_success "Connected to the tailnet as '$TS_HOSTNAME'"
fi

TS_IP="$(tailscale ip -4 2>/dev/null | head -1)"
[[ "$TS_IP" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Could not read the Tailscale IPv4 address (tailscale ip -4 gave '$TS_IP')"
# The server's Tailscale name (MagicDNS), read with OpenResty's Lua (resty + cjson)
TS_DNS="$(tailscale status --json 2>/dev/null | PATH="/usr/local/openresty/bin:$PATH" resty -e 'local j = require("cjson.safe").decode(io.read("*a")); local n = j and j.Self and j.Self.DNSName; if type(n) == "string" then io.write((n:gsub("%.$", ""))) end' 2>/dev/null)"
log_success "Tailscale address: $TS_IP${TS_DNS:+  (name: $TS_DNS)}"

#############################################################################
# 3. NGINX_LISTEN = 127.0.0.1:<port>,<tailscale ip>:<port>
#############################################################################
CURRENT="$(sed -n 's/\r$//; s/^NGINX_LISTEN=//p' "$ENV_FILE" | tail -1 | tr -d '"'"'")"
CURRENT="${CURRENT:-127.0.0.1:8080}"
PORT="$(echo "$CURRENT" | tr ',' '\n' | grep '^127\.0\.0\.1:' | head -1 | cut -d: -f2)"
[ -n "$PORT" ] || die "NGINX_LISTEN in .env has no 127.0.0.1:<port> entry"
# keep every entry that is not a Tailscale address (100.x), then add the current one
KEEP="$(echo "$CURRENT" | tr ',' '\n' | grep -v '^100\.' | grep -v '^$' | paste -sd, -)"
NEW="$KEEP,$TS_IP:$PORT"
if [ "$NEW" = "$CURRENT" ]; then
    log_success "NGINX_LISTEN already $NEW"
else
    cp "$ENV_FILE" "$ENV_FILE.before-tailscale"
    if grep -q '^NGINX_LISTEN=' "$ENV_FILE"; then
        sed -i "s|^NGINX_LISTEN=.*|NGINX_LISTEN=$NEW|" "$ENV_FILE"
    else
        echo "NGINX_LISTEN=$NEW" >> "$ENV_FILE"
    fi
    chmod 600 "$ENV_FILE"
    log_success "NGINX_LISTEN: $CURRENT -> $NEW (old .env kept as .env.before-tailscale)"
fi
# The address built into the users' downloaded wikis (/wiki/, step 14c). Set it unless an
# administrator put in an own address (anything that is not a Tailscale one).
USER_URL="http://${TS_DNS:-$TS_IP}:$PORT"
OLD_URL="$(sed -n 's/\r$//; s/^PUBLIC_SERVER_URL=//p' "$ENV_FILE" | tail -1 | tr -d '"'"'")"
if [ -z "$OLD_URL" ] || [[ "$OLD_URL" == *.ts.net* ]] || [[ "$OLD_URL" == *//100.* ]]; then
    if [ "$OLD_URL" != "$USER_URL" ]; then
        if grep -q '^PUBLIC_SERVER_URL=' "$ENV_FILE"; then
            sed -i "s|^PUBLIC_SERVER_URL=.*|PUBLIC_SERVER_URL=$USER_URL|" "$ENV_FILE"
        else
            echo "PUBLIC_SERVER_URL=$USER_URL" >> "$ENV_FILE"
        fi
        chmod 600 "$ENV_FILE"
    fi
    log_success "Address built into downloaded wikis: $USER_URL (PUBLIC_SERVER_URL)"
else
    log_info "PUBLIC_SERVER_URL kept as set by hand: $OLD_URL"
    USER_URL="$OLD_URL"
fi
bash "$SCRIPT_DIR/copy_repository.sh" --config-only || die "nginx.conf could not be updated"

#############################################################################
# 4. Restart and check
#############################################################################
if [ -f "$TARGET_BACKEND/logs/nginx.pid" ] && ps -p "$(cat "$TARGET_BACKEND/logs/nginx.pid")" -o comm= 2>/dev/null | grep -q nginx; then
    "$TARGET_BACKEND/stopNginX.sh" >/dev/null
fi
"$TARGET_BACKEND/startNginXBackground.sh" || die "The server did not start - see $TARGET_BACKEND/logs/error.log"
sleep 1
curl -s --max-time 10 "http://$TS_IP:$PORT/health" | grep -q '"database":"ok"' \
    || die "The wiki does not answer on http://$TS_IP:$PORT/health - see $TARGET_BACKEND/logs/error.log"
log_success "The wiki answers on the Tailscale address http://$TS_IP:$PORT"

echo
echo "=================================================================="
echo "  TAILSCALE ACCESS READY"
echo "=================================================================="
echo "Send the users this link (after they joined the tailnet):"
echo "    $USER_URL/wiki/        -> 'Download the wiki' (the server address is built in)"
echo "Admin panel:  $USER_URL/admin"
echo "(The wiki also works with http://$TS_IP:$PORT as Server URL.)"
echo
echo "Each user's PC: install Tailscale (tailscale.com/download) and log in to the SAME"
echo "tailnet (invite them in the Tailscale admin console). Without Tailscale the wiki"
echo "cannot be reached - that is intended."
echo
echo "IMPORTANT in the Tailscale admin console (login.tailscale.com -> Machines):"
echo "    this server -> ... -> 'Disable key expiry'. Otherwise the server drops out of the"
echo "    tailnet after about 6 months and nobody can reach the wiki."
