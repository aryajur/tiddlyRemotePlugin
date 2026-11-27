-- loginlimit - stops password guessing (step 10a)
--
-- After LOGIN_MAX_FAILURES wrong passwords for one username (default 5) within
-- LOGIN_LOCK_SECONDS (default 900 = 15 minutes), that username is locked for
-- LOGIN_LOCK_SECONDS: every login (even with the right password) and every own-password
-- change answers 429 "Too many failed logins ...". Unknown usernames are counted the same
-- way, so a lock reveals nothing about which usernames exist.
-- From one IP address at most 20 x LOGIN_MAX_FAILURES failures (default 100) are allowed
-- in that time, for any usernames together. Requests from the server computer itself
-- (127.0.0.1 / ::1: local tests, the admin on the server) are not IP-limited, so tests
-- can never lock out everything; the per-username limit applies to them too.
-- A successful login clears the count of that username; an administrator resetting the
-- password or enabling the user clears the lock (handlers/admin.lua).
--
-- The counts are kept in nginx memory (lua_shared_dict login_attempts in nginx.conf), shared
-- by all workers; a restart of nginx clears them.

local settings = require("settings")

local M = {}

local function dict()
    return ngx.shared and ngx.shared.login_attempts
end

local function maxFailures()
    local n = tonumber(settings.get("LOGIN_MAX_FAILURES"))
    return (n and n >= 1) and math.floor(n) or 5
end

local function lockSeconds()
    local n = tonumber(settings.get("LOGIN_LOCK_SECONDS"))
    return (n and n >= 1) and math.floor(n) or 900
end

local function ip()
    return ngx.var.remote_addr or "-"
end

local function isLocal(addr)
    return addr == "127.0.0.1" or addr == "::1"
end

-- Seconds until this username (or this IP address) may try again, or nil if not locked
function M.locked(username)
    local d = dict()
    if not d then return nil end
    local now = ngx.now()
    local untilUser = d:get("lock:u:" .. username)
    local untilIp = d:get("lock:ip:" .. ip())
    local wait = math.max(untilUser and (untilUser - now) or 0, untilIp and (untilIp - now) or 0)
    if wait > 0 then return math.ceil(wait) end
    return nil
end

local function count(d, kind, key, limit)
    local n = d:incr("fail:" .. kind .. ":" .. key, 1, 0, lockSeconds())
    if n and n >= limit then
        d:set("lock:" .. kind .. ":" .. key, ngx.now() + lockSeconds(), lockSeconds())
        d:delete("fail:" .. kind .. ":" .. key)
        return true
    end
    return false
end

-- A wrong password (or unknown username). Returns true if this failure started a lock.
function M.failed(username)
    local d = dict()
    if not d then return false end
    local lockedNow = count(d, "u", username, maxFailures())
    if not isLocal(ip()) then count(d, "ip", ip(), maxFailures() * 20) end
    if lockedNow then
        ngx.log(ngx.WARN, "LOGIN LOCKED: \"", username, "\" for ", lockSeconds(), " seconds after ",
            maxFailures(), " failed logins (last from ", ip(), ")")
    end
    return lockedNow
end

-- A successful login: forget this username's failures
function M.succeeded(username)
    local d = dict()
    if d then d:delete("fail:u:" .. username) end
end

-- An administrator reset the password or enabled the user: unlock at once
function M.clear(username)
    local d = dict()
    if d then
        d:delete("fail:u:" .. username)
        d:delete("lock:u:" .. username)
    end
end

-- The reply text for a locked login
function M.message(seconds)
    local minutes = math.max(1, math.ceil(seconds / 60))
    return "Too many failed logins. Try again in " .. minutes .. " minute" .. (minutes > 1 and "s" or "") ..
        " or ask an administrator."
end

return M
