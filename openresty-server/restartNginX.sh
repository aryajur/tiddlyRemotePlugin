#!/bin/bash
# Reload nginx by sending SIGHUP to the master process.
# Re-reads nginx.conf but does NOT re-read environment variables.
# If you've added/changed entries in .env, use stopNginX.sh + startNginX.sh
# so the master process inherits a fresh environment.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NGINX_PID_FILE="$SCRIPT_DIR/logs/nginx.pid"

kill -HUP $( cat "$NGINX_PID_FILE" )
