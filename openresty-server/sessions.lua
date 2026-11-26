-- sessions - login tokens, stored in the sessions table
-- Node counterpart: access-server/lib/sessions.js (kept them in memory)
--
--     sessions.create(username) -> token          valid for SESSION_TTL seconds (default 8 hours)
--     sessions.get(token)       -> username | nil (nil when unknown or expired)
--     sessions.destroy(token)                     (logout)
--     sessions.destroyUser(username)              (user deleted/disabled: log out everywhere)
--     sessions.ttlSeconds()
--
-- Only a SHA-256 of each token is stored, so a copy of the database contains no usable
-- logins. Unlike the Node server, logins SURVIVE a server restart, and every nginx
-- worker sees the same logins.

local db = require("db")
local crypto = require("crypto")
local settings = require("settings")

local M = {}

function M.ttlSeconds()
    local ttl = tonumber(settings.get("SESSION_TTL"))
    if ttl and ttl > 0 then return math.floor(ttl) end
    return 28800
end

function M.create(username)
    db.mustQuery("DELETE FROM sessions WHERE expires_at <= now()")
    local token = crypto.newToken()
    db.mustQuery([[INSERT INTO sessions (token_hash, username, expires_at)
        VALUES ($1, $2, now() + ($3 || ' seconds')::interval)]],
        crypto.sha256hex(token), username, tostring(M.ttlSeconds()))
    return token
end

function M.get(token)
    if type(token) ~= "string" or token == "" then return nil end
    local row = db.mustQueryOne("SELECT username FROM sessions WHERE token_hash = $1 AND expires_at > now()",
        crypto.sha256hex(token))
    return row and row.username or nil
end

function M.destroy(token)
    if type(token) ~= "string" or token == "" then return end
    db.mustQuery("DELETE FROM sessions WHERE token_hash = $1", crypto.sha256hex(token))
end

function M.destroyUser(username)
    db.mustQuery("DELETE FROM sessions WHERE username = $1", username)
end

return M
