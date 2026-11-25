#!/bin/bash
# Run a Lua tool of this server with OpenResty's "resty", with the settings from .env
# and the server folder on the Lua path. Usage, from the server folder:
#     tools/run.sh tools/crypto_check.lua [users.json user password]
#     tools/run.sh tools/db_check.lua
cd "$(dirname "${BASH_SOURCE[0]}")/.." || { echo "Error: cannot cd to the server folder"; exit 1; }
if [ -f .env ]; then
    set -a
    source <(sed 's/\r$//' .env)
    set +a
fi
export PATH="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin:$PATH"
exec resty --errlog-level error -I "$(pwd)" "$@"
