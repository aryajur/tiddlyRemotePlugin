-- Environment variable helper module
-- Provides a unified interface for environment variables
-- Reads are a cached os.getenv in every context. In OpenResty, set() goes
-- through lua-resty-env so the new value reaches the process environment.

local M = {}

-- Cache for environment variables
local env_cache = {}

-- Try to load resty.env if we're in OpenResty context
local env_module
local use_resty = false

-- Check if we're running in OpenResty/nginx context
if ngx then
    local log = require("log_helper")

    -- Try to load resty.env for OpenResty context
    local ok, resty_env = pcall(require, "resty.env")
    if ok then
        env_module = resty_env
        use_resty = true
    else
        -- Fall back to cached os.getenv if resty.env not installed
        if ngx.log then
            ngx.log(ngx.WARN, log.build_context(),"lua-resty-env not available, falling back to cached os.getenv")
        end
    end
end

-- Get environment variable
-- Never via resty.env.get: its fetch() logs every value it reads at DEBUG
-- ("env: NAME = value"), which put API keys and DB passwords into error.log
-- on any box running error_log at debug.
function M.get(name)
    -- Check cache first
    if env_cache[name] ~= nil then
        return env_cache[name]
    end
    -- Fall back to os.getenv and cache the result
    local value = os.getenv(name)
    env_cache[name] = value
    return value
end

-- Set environment variable
function M.set(name, value)
    if use_resty then
        -- resty.env.set calls setenv(3), so later requests in this worker see
        -- the new value; it does not log the value
        local previous, err = env_module.set(name, value)
        if not err then
            -- cache exactly what resty.env stores: a string, or nil = unset
            env_cache[name] = value and tostring(value) or nil
        end
        return previous, err
    else
        -- In CLI mode, just update the cache
        -- This provides the same behavior as resty.env - values persist within the process
        env_cache[name] = value
        return true
    end
end

-- Clear the cache (useful for testing)
function M.clear_cache()
    env_cache = {}
end

-- Check if we're using resty.env
function M.is_resty_env()
    return use_resty
end

-- Get the underlying module type for debugging
function M.get_module_type()
    if use_resty then
        return "resty.env"
    else
        return "cached os.getenv"
    end
end

-- Get all cached values (for debugging)
function M.get_cache()
    if not use_resty then
        return env_cache
    else
        return nil, "Cache not exposed in OpenResty (values may be secrets)"
    end
end

return M