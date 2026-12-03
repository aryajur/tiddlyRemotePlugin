#!/bin/bash
# Put the wiki's cron jobs (config/crontab.conf) into YOUR crontab - added next to any
# other jobs, never replacing them. Running it again replaces only the wiki's own block.
# Called by deploy_server.sh; on its own (as the user that runs the server):
#     deployment/install_crontab.sh            (install folder: TIDDLY_ROOT, default ~/tiddlyWiki)
#     deployment/install_crontab.sh --remove   take the wiki's block out again

TIDDLY_ROOT="${TIDDLY_ROOT:-$HOME/tiddlyWiki}"
BACKEND="$TIDDLY_ROOT/backend"
TEMPLATE="$BACKEND/config/crontab.conf"
BEGIN="# >>> tiddlywiki $BACKEND >>>"
END="# <<< tiddlywiki $BACKEND <<<"

if [ "$EUID" -eq 0 ]; then
    echo "[ERROR] Run this as the user that runs the server, not as root."
    exit 1
fi

# The current crontab without our block (no crontab yet -> empty)
CURRENT="$(crontab -l 2>/dev/null | awk -v b="$BEGIN" -v e="$END" '$0==b{skip=1;next} $0==e{skip=0;next} !skip')"

if [ "$1" = "--remove" ]; then
    printf '%s\n' "$CURRENT" | sed '/^$/N;/^\n$/D' | crontab -
    echo "[SUCCESS] Wiki cron jobs removed. Now: crontab -l"
    exit 0
fi

if [ ! -f "$TEMPLATE" ]; then
    echo "[ERROR] $TEMPLATE not found (copy the server first)"
    exit 1
fi
BLOCK="$(sed -e "s|__BACKEND_PATH__|$BACKEND|g" -e "s|__ROOT_PATH__|$TIDDLY_ROOT|g" "$TEMPLATE" \
    | sed -n "\|^# >>> tiddlywiki |,\|^# <<< tiddlywiki |p")"
if [ -z "$BLOCK" ]; then
    echo "[ERROR] no '# >>> tiddlywiki' block in $TEMPLATE"
    exit 1
fi

if [ -n "$CURRENT" ]; then
    printf '%s\n\n%s\n' "$CURRENT" "$BLOCK" | sed '/^$/N;/^\n$/D' | crontab -
else
    printf '%s\n' "$BLOCK" | crontab -
fi
if crontab -l 2>/dev/null | grep -qF "$BEGIN"; then
    echo "[SUCCESS] Wiki cron jobs installed (start at boot, nightly database backup). Check: crontab -l"
else
    echo "[ERROR] the crontab could not be written"
    exit 1
fi
