-- Centralized response handler - the house response.lua (MuhoortLLM, from
-- MuhoortService/response.lua), used unchanged by the TiddlyWiki server except for
-- the block marked "TiddlyWiki server addition" below.

local json = require("cjson")
local log = require("log_helper")
local ngx = ngx

local M = {}

-- TiddlyWiki server addition ------------------------------------------------
-- Lua has ONE table type for lists and objects, so cjson writes an EMPTY table as
-- {}. The plugin and the admin panel expect [] for lists ("no tiddlers", "no tags"),
-- so every list in a reply goes through response.array(). Lists read from JSON
-- (request bodies, jsonb columns via pgmoon) keep their [] thanks to the first line.
json.decode_array_with_array_mt(true)
json.encode_escape_forward_slash(false)   -- "a/b" stays "a/b" (as the Node server writes it)

function M.array(t)
    return setmetatable(t or {}, json.array_mt)
end
-- end of TiddlyWiki server addition ------------------------------------------

-- Response structure constants
M.RESPONSE_CODES = {
    SUCCESS = ngx.HTTP_OK,
    INVALID_REQUEST = ngx.HTTP_BAD_REQUEST,
    UNAUTHORIZED = ngx.HTTP_UNAUTHORIZED,
    FORBIDDEN = ngx.HTTP_FORBIDDEN,
    NOT_FOUND = ngx.HTTP_NOT_FOUND,
    INTERNAL_ERROR = ngx.HTTP_INTERNAL_SERVER_ERROR,
    
    -- OAuth specific codes
    OAUTH_TOKEN_EXPIRED = 1001,
    OAUTH_TOKEN_INVALID = 1002,
    OAUTH_REFRESH_FAILED = 1003,
    OAUTH_SCOPE_INSUFFICIENT = 1004,
    
    -- Sync specific codes
    SYNC_IN_PROGRESS = 2001,
    SYNC_FAILED = 2002,
    SYNC_PARTIAL = 2003,
    SYNC_REQUIRED = 2004,
    
    -- Data specific codes
    DATA_VALIDATION_ERROR = 3001,
    DATA_CONFLICT = 3002,
    DATA_NOT_FOUND = 3003
}

-- Response messages mapping
M.RESPONSE_MESSAGES = {
    [M.RESPONSE_CODES.SUCCESS] = "Success",
    [M.RESPONSE_CODES.INVALID_REQUEST] = "Invalid request",
    [M.RESPONSE_CODES.UNAUTHORIZED] = "Unauthorized",
    [M.RESPONSE_CODES.FORBIDDEN] = "Forbidden",
    [M.RESPONSE_CODES.NOT_FOUND] = "Not found",
    [M.RESPONSE_CODES.INTERNAL_ERROR] = "Internal server error",
    
    [M.RESPONSE_CODES.OAUTH_TOKEN_EXPIRED] = "OAuth token expired",
    [M.RESPONSE_CODES.OAUTH_TOKEN_INVALID] = "OAuth token invalid",
    [M.RESPONSE_CODES.OAUTH_REFRESH_FAILED] = "OAuth token refresh failed",
    [M.RESPONSE_CODES.OAUTH_SCOPE_INSUFFICIENT] = "OAuth scope insufficient",
    
    [M.RESPONSE_CODES.SYNC_IN_PROGRESS] = "Sync in progress",
    [M.RESPONSE_CODES.SYNC_FAILED] = "Sync failed",
    [M.RESPONSE_CODES.SYNC_PARTIAL] = "Sync partially completed",
    [M.RESPONSE_CODES.SYNC_REQUIRED] = "Sync required",
    
    [M.RESPONSE_CODES.DATA_VALIDATION_ERROR] = "Data validation error",
    [M.RESPONSE_CODES.DATA_CONFLICT] = "Data conflict",
    [M.RESPONSE_CODES.DATA_NOT_FOUND] = "Data not found"
}

-- Create standardized response structure
-- @param code: Response code from M.RESPONSE_CODES
-- @param data: Response data (optional)
-- @param meta: Metadata (optional)
-- @param custom_message: Custom message to override default (optional)
function M.createResponse(code, data, meta, custom_message)
    -- Automatically include app version info and request ID from request context if available
    local final_meta = meta or {}

    -- Add app version information
    if ngx.ctx.app_versions then
        final_meta = M.mergeMeta(final_meta, {app_versions = ngx.ctx.app_versions})
    end

    -- Add request ID for log correlation
    -- Cache request_id in ngx.ctx to ensure consistency across all code paths
    -- ngx.var.request_id generates a new UUID on each access (OpenResty known issue)
    -- See: https://forum.openresty.us/d/6183-88444f582f41cd0b62d2347cda06314f
    if not ngx.ctx.cached_request_id then
        ngx.ctx.cached_request_id = ngx.var.request_id
    end
    if ngx.ctx.cached_request_id then
        final_meta = M.mergeMeta(final_meta, {request_id = ngx.ctx.cached_request_id})
    end

    -- Call meta enricher if registered by the controller (e.g., to add provider status)
    if ngx.ctx.meta_enricher and type(ngx.ctx.meta_enricher) == "function" then
        local ok, extra_meta = pcall(ngx.ctx.meta_enricher, final_meta)
        if ok and extra_meta then
            final_meta = M.mergeMeta(final_meta, extra_meta)
        end
    end

    local response = {
        RESP = code == M.RESPONSE_CODES.SUCCESS and "SUCCESS" or "ERROR",
        CODE = code,
        MSG = custom_message or M.RESPONSE_MESSAGES[code] or "Unknown error",
        DATA = data or {},
        META = final_meta
    }

    return response
end

-- Send JSON response with proper HTTP status (compatible with root.lua architecture)
-- Always returns true to stop root.lua from looking for HTML files
-- @param code: Response code from M.RESPONSE_CODES
-- @param data: Response data (optional)
-- @param meta: Metadata (optional)
-- @param custom_message: Custom message to override default (optional)
function M.sendResponse(code, data, meta, custom_message)
    local response = M.createResponse(code, data, meta, custom_message)
    
    -- Set appropriate HTTP status code
    local http_status = 200
    if code >= 400 and code < 500 then
        http_status = code
    elseif code >= 500 then
        http_status = 500
    elseif code >= 1000 then
        -- Custom error codes map to specific HTTP statuses
        if code == M.RESPONSE_CODES.DATA_CONFLICT then
            http_status = 409  -- HTTP Conflict for duplicate data
        else
            http_status = 400  -- Default to Bad Request for other client errors
        end
    end
    
    ngx.status = http_status
    ngx.header.content_type = "application/json"
    ngx.say(json.encode(response))

    -- Log the response for audit trail
    ngx.log(ngx.INFO, log.build_context(),"HTTP response sent: code="..tostring(code).." http_status="..tostring(http_status).." success="..tostring(response.RESP))

    -- Always return true to stop root.lua from looking for HTML files
    return true
end

-- Convenience functions for common responses
function M.success(data, meta)
    return M.sendResponse(M.RESPONSE_CODES.SUCCESS, data, meta)
end

function M.error(code, custom_message, meta)
    return M.sendResponse(code, nil, meta, custom_message)
end

function M.oauthError(code, provider, action, custom_message)
    local meta = {
        provider = provider,
        action = action,
        oauth_error = true
    }
    return M.sendResponse(code, nil, meta, custom_message)
end

-- Helper function to create pagination metadata
function M.createPaginationMeta(page, page_size, total_count, has_more)
    return {
        pagination = {
            page = page,
            page_size = page_size,
            total_count = total_count,
            has_more = has_more
        }
    }
end

-- Helper function to create performance metadata
function M.createPerformanceMeta(source, query_time, cache_hit)
    return {
        performance = {
            source = source,
            query_time = query_time,
            cache_hit = cache_hit
        }
    }
end

-- Helper function to merge multiple metadata objects
function M.mergeMeta(...)
    local result = {}
    for _, meta in ipairs({...}) do
        if meta then
            for k, v in pairs(meta) do
                result[k] = v
            end
        end
    end
    return result
end

-- Backward compatibility function (for legacy RESP format)
function M.legacyResponse(success, message, data)
    if success then
        return M.sendResponse(M.RESPONSE_CODES.SUCCESS, data)
    else
        return M.sendResponse(M.RESPONSE_CODES.INTERNAL_ERROR, nil, nil, message)
    end
end

return M