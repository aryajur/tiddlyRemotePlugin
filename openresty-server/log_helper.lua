-- log_helper.lua
-- Provides consistent logging with request context injection for OpenResty/nginx
-- Automatically includes: version, request_id, userid, ip, device_id, platform, app_version in logs
--
-- USAGE:
--   Method 1 (Recommended - shows correct file:line in logs):
--     local log = require("log_helper")
--     ngx.log(ngx.INFO, log.build_context(), "Your message here")
--
--   Method 2 (Convenience wrappers - shows log_helper.lua line numbers):
--     local log = require("log_helper")
--     log.info("Your message here")

local globals = require("globals")
local M = {}

-- Helper to build context string from available ngx.ctx and ngx.var data
-- This is the recommended way to use this module - call build_context() and pass
-- the result as the second parameter to ngx.log() for proper file:line reporting
function M.build_context()
    local parts = {}

    -- Version (always included first)
    if globals._VERSION then
        table.insert(parts, "v=" .. globals._VERSION)
    end

    -- Request ID - cache in ngx.ctx to ensure consistency across all log calls
    -- OpenResty's ngx.var.request_id generates a new UUID on each access (known issue)
    -- See: https://forum.openresty.us/d/6183-88444f582f41cd0b62d2347cda06314f
    if not ngx.ctx.cached_request_id then
        ngx.ctx.cached_request_id = ngx.var.request_id
    end
    local request_id = ngx.ctx.cached_request_id
    if request_id then
        table.insert(parts, "rid=" .. request_id)
    end

    -- User ID (set by userAuth in ngx.ctx)
    if ngx.ctx.userid then
        table.insert(parts, "uid=" .. ngx.ctx.userid)
    end

    -- Client IP
    local ip = ngx.var.remote_addr
    if ip then
        table.insert(parts, "ip=" .. ip)
    end

    -- Device UUID (from request header or body, stored in ngx.ctx)
    if ngx.ctx.device_id then
        table.insert(parts, "did=" .. ngx.ctx.device_id)
    end

    -- Platform (from request header or body, stored in ngx.ctx)
    if ngx.ctx.platform then
        table.insert(parts, "plat=" .. ngx.ctx.platform)
    end

    -- App Version (from request header or body, stored in ngx.ctx)
    if ngx.ctx.app_version then
        table.insert(parts, "appv=" .. ngx.ctx.app_version)
    end

    if #parts > 0 then
        return "[" .. table.concat(parts, " ") .. "] "
    else
        return ""
    end
end

-- Logging functions matching ngx.log levels
-- Each function automatically injects context before the message
-- NOTE: These convenience wrappers will show log_helper.lua line numbers in logs.
--       For correct file:line reporting, use ngx.log(level, M.build_context(), msg) instead.

function M.debug(...)
    ngx.log(ngx.DEBUG, M.build_context(), ...)
end

function M.info(...)
    ngx.log(ngx.INFO, M.build_context(), ...)
end

function M.notice(...)
    ngx.log(ngx.NOTICE, M.build_context(), ...)
end

function M.warn(...)
    ngx.log(ngx.WARN, M.build_context(), ...)
end

function M.err(...)
    ngx.log(ngx.ERR, M.build_context(), "!!! ", ...)
end

function M.crit(...)
    ngx.log(ngx.CRIT, M.build_context(), ...)
end

function M.alert(...)
    ngx.log(ngx.ALERT, M.build_context(), ...)
end

function M.emerg(...)
    ngx.log(ngx.EMERG, M.build_context(), ...)
end

-- Utility to set device ID from request
-- Call this early in request processing after extracting device_id from request body/headers
-- @param device_id: Device UUID string from client request
function M.set_device_id(device_id)
    if device_id and device_id ~= "" then
        ngx.ctx.device_id = device_id
    end
end

-- Call this early in request processing after extracting platform from request body/headers
-- @param platform: Platform string from client request (e.g., "android", "ios", "web")
function M.set_platform(platform)
    if platform and platform ~= "" then
        ngx.ctx.platform = platform
    end
end

-- Call this early in request processing after extracting app_version from request body/headers
-- @param app_version: App version string from client request (e.g., "1.2.3", "A.2025.06.12.01")
function M.set_app_version(app_version)
    if app_version and app_version ~= "" then
        ngx.ctx.app_version = app_version
    end
end

return M
