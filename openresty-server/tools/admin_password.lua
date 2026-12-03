-- admin_password - set a user's password directly in the database (server console only).
-- For when nobody can log in to the admin panel any more (forgotten admin password,
-- the only admin disabled), and to create an administrator without the browser.
--
-- Do not run this file directly: use tools/admin_password.sh, which asks for the
-- password without showing it and hands it over in the NEW_PASSWORD environment
-- variable (never on the command line, where other users of the server could see it).
--
--     tools/admin_password.sh <username>            set the password (user exists) or
--                                                   create <username> as an administrator
--     tools/admin_password.sh <username> --admin    also make an existing user an administrator
--
-- What it does for an EXISTING user: new password, account enabled, all of the user's
-- logins ended (they log in again). For a NEW user: created as an administrator.
-- Written to the audit_log as actor "server-console".
-- A login lock (5 wrong passwords) lives in the running server's memory: it ends after
-- 15 minutes, or at once with ./stopNginX.sh and a new start.

local db = require("db")
local crypto = require("crypto")
local users = require("users")

local name = users.normalizeName(arg[1])
local makeAdmin = arg[2] == "--admin"
local password = os.getenv("NEW_PASSWORD")

local function fail(msg)
    print("ERROR: " .. msg)
    os.exit(1)
end

if name == "" or (arg[2] and not makeAdmin) then
    fail("usage: tools/admin_password.sh <username> [--admin]")
end
local problem = users.checkUsername(name) or users.checkPassword(password)
if problem then fail(problem) end

local status = db.status()
if status ~= "ok" then
    fail("database " .. status .. " - is .env right, and have the migrations run (models/postgresql/migrate.sh)?")
end

local hash = crypto.hashPassword(password)
local ok, err, what = db.transaction(function(q)
    local rows, e = q("SELECT username, is_admin, disabled FROM users WHERE username = $1 FOR UPDATE", name)
    if not rows then return nil, e end
    local text
    if rows[1] then
        local u = rows[1]
        local r, e2 = q("UPDATE users SET password_hash = $2, disabled = false, is_admin = (is_admin OR $3) WHERE username = $1",
            name, hash, makeAdmin)
        if not r then return nil, e2 end
        q("DELETE FROM sessions WHERE username = $1", name)
        local changes = { "password set" }
        if u.disabled then changes[#changes + 1] = "account enabled" end
        if makeAdmin and not u.is_admin then changes[#changes + 1] = "made administrator" end
        text = 'updated user "' .. name .. '": ' .. table.concat(changes, ", ")
        if not (u.is_admin or makeAdmin) then
            text = text .. " (not an administrator - add --admin for that)"
        end
    else
        local r, e2 = q("INSERT INTO users (username, password_hash, is_admin) VALUES ($1, $2, true)", name, hash)
        if not r then return nil, e2 end
        text = 'created user "' .. name .. '" (administrator)'
    end
    local r, e3 = q("INSERT INTO audit_log (actor, action) VALUES ('server-console', $1)", text)
    if not r then return nil, e3 end
    return true, text
end)

if not ok then fail(tostring(err)) end
print("OK: " .. tostring(err or what))
print("Log in with the new password. If the login says \"Too many failed logins\", wait 15 minutes")
print("or restart the server (./stopNginX.sh, then start it again).")
