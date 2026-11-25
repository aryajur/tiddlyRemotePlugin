#!/bin/bash
# Gracefully stop nginx - waits for current requests to finish.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NGINX_PID_FILE="$SCRIPT_DIR/logs/nginx.pid"

if [ ! -f "$NGINX_PID_FILE" ]; then
    echo "Error: nginx.pid file not found at $NGINX_PID_FILE"
    echo "Nginx may not be running."
    exit 1
fi

PID=$(cat "$NGINX_PID_FILE")

if [ -z "$PID" ]; then
    echo "Error: PID file is empty"
    exit 1
fi

echo "Stopping nginx (PID: $PID) gracefully..."
kill -QUIT "$PID"

# Wait for nginx to stop
echo "Waiting for nginx to stop..."
while kill -0 "$PID" 2>/dev/null; do
    sleep 1
done

echo "Nginx stopped."
