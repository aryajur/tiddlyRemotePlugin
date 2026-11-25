-- request - helpers to read the incoming request
-- Node counterpart: access-server/lib/request.js  (handlers call response.error(code, msg))
--
--     request.dispatch({ GET = f, ... }) -> handler that picks f by HTTP method (405 otherwise)
--     request.query(name)                -> query string value or ""
--     request.bearerToken()              -> token from "Authorization: Bearer <token>" or ""
--     request.isLocal()                  -> true if the request comes from this computer
--
-- Added in step 12c with the tiddler API: jsonBody() and titleFromUri().

local response = require("response")

local M = {}

-- The route table matches on the URL only (as root.lua does); this picks the function per method
function M.dispatch(handlers)
    return function(...)
        local handler = handlers[ngx.req.get_method()]
        if not handler then
            return response.error(405, "Method not allowed")
        end
        return handler(...)
    end
end

-- Value of a query string parameter, e.g. request.query("q") for /api/search?q=abc
function M.query(name)
    local value = ngx.req.get_uri_args()[name]
    if type(value) == "table" then value = value[1] end   -- ?q=a&q=b -> "a" (as in Node)
    if type(value) ~= "string" then return "" end         -- missing, or "?q" without a value
    return value
end

-- Login token from "Authorization: Bearer <token>", or "" if none
function M.bearerToken()
    local header = ngx.var.http_authorization or ""
    local token = header:match("^%s*[Bb][Ee][Aa][Rr][Ee][Rr]%s+(%S+)%s*$")
    return token or ""
end

-- true if the request comes from this computer (127.0.0.1 / ::1)
function M.isLocal()
    local ip = ngx.var.remote_addr or ""
    return ip == "127.0.0.1" or ip == "::1"
end

return M
