#!/bin/bash
# Start the server in the BACKGROUND - it keeps running after you close the SSH session.
# (startNginX.sh runs in the foreground: right for development, where Ctrl+C stops it.)
# Used on the server by cron at boot (config/crontab.conf) and by the deployment scripts.
#     ./startNginXBackground.sh       start; output in logs/nginx_start.log
#     ./stopNginX.sh                  stop
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" || exit 1
mkdir -p logs

if [ -f logs/nginx.pid ] && ps -p "$(cat logs/nginx.pid)" -o comm= 2>/dev/null | grep -q nginx; then
    echo "Already running (PID $(cat logs/nginx.pid))."
    exit 0
fi

echo "=== $(date '+%Y-%m-%d %H:%M:%S') start ===" >> logs/nginx_start.log

# nginx cannot start if an address it should listen on does not exist yet. At boot the
# Tailscale address (NGINX_LISTEN, step 14b) appears only once Tailscale has connected,
# which can be after cron starts this script - so wait for it (at most 2 minutes).
LISTEN=""
[ -f .env ] && LISTEN="$(sed -n 's/\r$//; s/^NGINX_LISTEN=//p' .env | tail -1 | tr -d '"'"'" | tr ',' ' ')"
for addr in $LISTEN; do
    host="${addr%:*}"
    case "$host" in 127.*|\[*) continue ;; esac
    for i in $(seq 1 120); do
        ip -o -4 addr show 2>/dev/null | grep -q " inet $host/" && break
        [ "$i" -eq 1 ] && echo "Waiting for the address $host (Tailscale) to appear ..." | tee -a logs/nginx_start.log
        sleep 1
    done
    if ! ip -o -4 addr show 2>/dev/null | grep -q " inet $host/"; then
        echo "WARNING: address $host still missing after 2 minutes - is Tailscale connected? (tailscale status)" | tee -a logs/nginx_start.log
    fi
done
nohup "$SCRIPT_DIR/startNginX.sh" >> logs/nginx_start.log 2>&1 &

# nginx writes its PID file once it runs; give it a few seconds
for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    if [ -f logs/nginx.pid ] && ps -p "$(cat logs/nginx.pid)" -o comm= 2>/dev/null | grep -q nginx; then
        echo "Started (PID $(cat logs/nginx.pid)). Output: logs/nginx_start.log  Errors: logs/error.log"
        exit 0
    fi
done
echo "ERROR: the server did not start. Last lines of logs/nginx_start.log:"
tail -n 15 logs/nginx_start.log
exit 1
