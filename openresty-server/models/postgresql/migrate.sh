#!/bin/bash
# Run the database migrations (house migrations.lua) with the settings from the
# server's .env. Usage, from the server folder (WSL / the server):
#     models/postgresql/migrate.sh                         run all migrations not yet done
#     models/postgresql/migrate.sh 202611241030            run them up to (not including) that one
#     models/postgresql/migrate.sh 202611241010 CLEAN      undo them back to (not including) that one
#     models/postgresql/migrate.sh CLEAN                   undo ALL (deletes the database!)
#
# Which Lua runs migrations.lua:
#   - the house portable Lua (../Lua/lua-muhoort next to backend/) when it exists - the
#     production setup made by deployment/install_lua.sh
#   - otherwise OpenResty's "resty" command (development; uses pgmoon from opm)

cd "$(dirname "${BASH_SOURCE[0]}")" || { echo "Error: cannot cd to script directory"; exit 1; }

ENV_FILE="../../.env"
if [ ! -f "$ENV_FILE" ]; then
    echo "Error: .env file not found in the server folder (copy .env.example to .env)."
    exit 1
fi
# Load .env like startNginX.sh does (Windows line endings removed first)
set -a
source <(sed 's/\r$//' "$ENV_FILE")
set +a

if [ -z "$DB_PASSWORD" ]; then
    echo "Error: DB_PASSWORD is not set in .env"
    exit 1
fi
echo "Database: ${DB_USER:-postgres}@${DB_HOST:-localhost}:${DB_PORT:-5432}/${DB_NAME:-tiddlywiki}"

LUA_MUHOORT="$(cd ../../.. && pwd)/Lua/lua-muhoort"
if [ -x "$LUA_MUHOORT" ]; then
    exec "$LUA_MUHOORT" migrations.lua tiddly.remote "$@"
fi
export PATH="/usr/local/openresty/bin:/usr/local/openresty/nginx/sbin:$PATH"
# --errlog-level error: resty would warn about every global the house migration files
# set on purpose (migrations, connectDB, _ERR, ...)
exec resty --errlog-level error migrations.lua tiddly.remote "$@"
