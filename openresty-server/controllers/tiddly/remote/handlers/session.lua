-- Login endpoints
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/session.js
--
--   POST /api/setup   {username, password} -> create the FIRST administrator, only while
--                     no user exists, and only from this computer (unless
--                     SETUP_ALLOW_REMOTE=true). DATA: { token, user, expiresIn }
--   POST /api/login   {username, password} -> DATA: { token, user, expiresIn }
--   POST /api/logout  (logged in)          -> ends this login
--   GET  /api/me      (logged in)          -> DATA: the current user
--
-- Wrong username and wrong password give the SAME reply, so nobody can find out which
-- usernames exist (an unknown user costs the same time as a wrong password).

local log = require("log_helper")
local request = require("request")
local response = require("response")
local settings = require("settings")
local crypto = require("crypto")
local db = require("db")
local sessions = require("sessions")
local users = require("users")
local loginlimit = require("loginlimit")

local M = {}

-- Read {username, password} from the body; returns { username, password } or { error }
local function credentials()
    local body = request.jsonBody()
    if body.error then return { error = body.error } end
    local data = type(body.data) == "table" and body.data or {}
    if type(data.username) ~= "string" or type(data.password) ~= "string" or
       users.normalizeName(data.username) == "" or data.password == "" then
        return { error = "username and password are required" }
    end
    return { username = users.normalizeName(data.username), password = data.password }
end

local function loginReply(record)
    return response.success({
        token = sessions.create(record.username),
        user = users.publicUser(record),
        expiresIn = sessions.ttlSeconds(),
    })
end

function M.setup(path)
    if users.userCount() > 0 then
        return response.error(409, "Setup already done: an administrator exists. Log in instead.")
    end
    if not request.isLocal() and settings.get("SETUP_ALLOW_REMOTE") ~= "true" then
        return response.error(403, "First-time setup is only allowed from the server computer itself")
    end
    local c = credentials()
    if c.error then return response.error(400, c.error) end
    local problem = users.checkUsername(c.username) or users.checkPassword(c.password)
    if problem then return response.error(400, problem) end

    -- Only if there is still no user (two set-ups at the same moment: one wins)
    local inserted = db.mustQuery([[INSERT INTO users (username, password_hash, is_admin)
        SELECT $1, $2, true WHERE NOT EXISTS (SELECT 1 FROM users)]],
        c.username, crypto.hashPassword(c.password))
    if (inserted.affected_rows or 0) == 0 then
        return response.error(409, "Setup already done: an administrator exists. Log in instead.")
    end
    ngx.log(ngx.NOTICE, log.build_context(), 'SETUP: first administrator "', c.username, '" created')
    return loginReply(users.getUser(c.username))
end

function M.login(path)
    local c = credentials()
    if c.error then return response.error(400, c.error) end

    -- Too many wrong passwords for this username: refused without checking (step 10a)
    local wait = loginlimit.locked(c.username)
    if wait then
        ngx.log(ngx.WARN, log.build_context(), 'LOGIN REFUSED: "', c.username, '" is locked (', wait, ' s left)')
        return response.error(429, loginlimit.message(wait))
    end

    local record = users.getUser(c.username)
    if not record then
        crypto.burnTime(c.password)   -- same response time as a wrong password
        loginlimit.failed(c.username)
        ngx.log(ngx.WARN, log.build_context(), 'LOGIN FAILED: unknown user "', c.username, '"')
        return response.error(401, "Invalid username or password")
    end
    if not crypto.verifyPassword(c.password, record.passwordHash) then
        loginlimit.failed(c.username)
        ngx.log(ngx.WARN, log.build_context(), 'LOGIN FAILED: wrong password for "', c.username, '"')
        return response.error(401, "Invalid username or password")
    end
    loginlimit.succeeded(c.username)
    if record.disabled then
        ngx.log(ngx.WARN, log.build_context(), 'LOGIN REFUSED: account disabled "', c.username, '"')
        return response.error(403, "This account is disabled. Ask an administrator.")
    end
    ngx.ctx.userid = record.username
    ngx.log(ngx.NOTICE, log.build_context(), 'LOGIN: "', c.username, '"')
    return loginReply(record)
end

function M.logout(path)
    if ngx.ctx.token then
        sessions.destroy(ngx.ctx.token)
        ngx.log(ngx.NOTICE, log.build_context(), 'LOGOUT: "', ngx.ctx.user.username, '"')
    end
    return response.success({})
end

function M.me(path)
    local record = users.getUser(ngx.ctx.user.username)
    local data = users.publicUser(record)
    data.authMode = "users"
    return response.success(data)
end

return M
