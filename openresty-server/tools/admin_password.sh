#!/bin/bash
# Set a user's password, or create an administrator, directly in the database.
# Run on the server, in the server folder (backend):
#     tools/admin_password.sh <username>            new password (user exists) / new administrator
#     tools/admin_password.sh <username> --admin    also make an existing user an administrator
# The password is asked twice and never shown. See tools/admin_password.lua.
cd "$(dirname "${BASH_SOURCE[0]}")/.." || { echo "Error: cannot cd to the server folder"; exit 1; }

if [ -z "$1" ]; then
    echo "Usage: tools/admin_password.sh <username> [--admin]"
    exit 1
fi

read -r -s -p "New password for $1 (at least 8 characters): " PW1; echo
read -r -s -p "The same password again: " PW2; echo
if [ "$PW1" != "$PW2" ]; then
    echo "ERROR: the two passwords are not the same - nothing changed."
    exit 1
fi

NEW_PASSWORD="$PW1" exec tools/run.sh tools/admin_password.lua "$@"
