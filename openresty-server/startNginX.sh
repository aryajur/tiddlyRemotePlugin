#!/bin/bash
# Secure startup script for the TiddlyWiki remote storage server
# House startNginX.sh (MuhoortLLM / MuhoortService): sources the server's .env,
# validates the required variables, then starts nginx in the FOREGROUND
# (nginx.conf: daemon off) - Ctrl+C or ./stopNginX.sh stops it.
#
#   WSL terminal, inside openresty-server:  ./startNginX.sh
#   Git Bash, project root:                 wsl bash ./openresty-server/startNginX.sh

# Ensure the OpenResty nginx binary is on PATH (cron / certbot hooks run with a
# minimal PATH). These match the directories install_openresty.sh installs to.
export PATH="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin:$PATH"

# cd to this script's own directory so ".env", "conf/" and the `pwd` prefix below
# resolve regardless of the caller's working directory.
cd "$(dirname "${BASH_SOURCE[0]}")" || { echo "Error: cannot cd to script directory"; exit 1; }

if [ ! -f ".env" ]; then
    echo "Error: .env file not found!"
    echo "Run this from the server folder (openresty-server, on the server: backend)."
    echo "Create .env from .env.example."
    exit 1
fi

# Load environment variables from .env. set -a exports each assignment so nginx
# and env_helper.lua see them. (Windows line endings are removed first, so a .env
# edited on Windows works too.)
set -a
source <(sed 's/\r$//' .env)
set +a

# Required variables
if [ -z "$DB_PASSWORD" ] || [[ "$DB_PASSWORD" == replace_with* ]]; then
    echo "Error: DB_PASSWORD is not set in .env (still the template value?)"
    exit 1
fi

LISTEN=$(grep -E '^[[:space:]]*listen[[:space:]]' conf/nginx.conf | sed 's/^[[:space:]]*listen[[:space:]]*//; s/;.*//' | tr '\n' ' ')

echo "Starting the TiddlyWiki remote storage server with secure configuration..."
echo "Domain:             ${SUBDOMAIN:+${SUBDOMAIN}.}${DOMAIN:-localhost}"
echo "Listening on:       ${LISTEN}"
echo "Auth mode:          ${AUTH_MODE:-users}"
echo "Database:           ${DB_USER:-tiddlywiki}@${DB_HOST:-127.0.0.1}:${DB_PORT:-5432}/${DB_NAME:-tiddlywiki}"
echo "Ungrouped tiddlers: ${UNGROUPED_POLICY:-admin}"
echo "CORS origin:        ${CORS_ORIGIN:-*}"
echo "Logs:               $(pwd)/logs/error.log"

mkdir -p logs

# Already running (e.g. started at boot)? Then do not start a second one.
if [ -f logs/nginx.pid ] && ps -p "$(cat logs/nginx.pid)" -o comm= 2>/dev/null | grep -q nginx; then
    echo "Already running (PID $(cat logs/nginx.pid)). Stop it first with ./stopNginX.sh"
    exit 0
fi

# Start nginx with the project-rooted config so $prefix in nginx.conf resolves to
# this folder (pwd). -e: write early start-up messages to our log, not the default one.
nginx -p `pwd`/ -c conf/nginx.conf -e logs/error.log
