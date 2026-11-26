-- auth - decides whether a request may run its handler
-- Node counterpart: access-server/lib/auth.js
--
--     auth.required(handler)  -> runs handler only for a logged-in user
--     auth.adminOnly(handler) -> runs handler only for an administrator
--
-- Used in the route table:  { uri = ..., handler = auth.required(tiddlers.list) }
-- After the check: ngx.ctx.user = { username, groups, groupSet, defaultGroup, isAdmin }
-- (ngx.ctx.userid is also set, so the house log_helper writes uid=<name> in log lines).
--
-- "Authorization: Bearer <token>" from POST /api/login. The user is re-read from the
-- database on EVERY request, so a changed group, a disabled or deleted user takes effect
-- at once. This server only knows user logins (AUTH_MODE=users); there is no API-key mode.

local response = require("response")
local request = require("request")
local settings = require("settings")
local sessions = require("sessions")
local users = require("users")

local M = {}

function M.mode()
    return settings.get("AUTH_MODE")
end

-- The caller as seen by handlers
function M.makeUser(record)
    local groupSet = {}
    for _, g in ipairs(record.groups or {}) do groupSet[g] = true end
    return {
        username = record.username,
        groups = record.groups or {},
        groupSet = groupSet,
        defaultGroup = record.defaultGroup,
        isAdmin = record.isAdmin == true,
    }
end

-- Identify the caller. Returns nil (and has already replied with 401) if not allowed.
local function identify()
    if M.mode() ~= "users" then
        response.error(500, "AUTH_MODE '" .. tostring(M.mode()) .. "' is not supported (only 'users')")
        return nil
    end
    local token = request.bearerToken()
    if token == "" then
        response.error(401, "Login required")
        return nil
    end
    local username = sessions.get(token)
    if not username then
        response.error(401, "Session expired or invalid, please log in")
        return nil
    end
    local record = users.getUser(username)
    if not record or record.disabled then
        sessions.destroy(token)
        response.error(401, "Session expired or invalid, please log in")
        return nil
    end
    ngx.ctx.token = token
    ngx.ctx.userid = record.username
    return M.makeUser(record)
end

function M.required(handler)
    return function(...)
        local user = identify()
        if not user then return true end
        ngx.ctx.user = user
        return handler(...)
    end
end

function M.adminOnly(handler)
    return function(...)
        local user = identify()
        if not user then return true end
        if not user.isAdmin then
            return response.error(403, "Administrator only")
        end
        ngx.ctx.user = user
        return handler(...)
    end
end

return M
