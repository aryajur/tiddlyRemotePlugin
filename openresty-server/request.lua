-- request - helpers to read the incoming request
-- Node counterpart: access-server/lib/request.js  (handlers call response.error(code, msg))
--
--     request.jsonBody()                 -> { data = ... } or { error = "..." }
--     request.titleFromUri(prefix)       -> tiddler title from the raw URL, or nil
--     request.query(name)                -> query string value or ""
--     request.bearerToken()              -> token from "Authorization: Bearer <token>" or ""
--     request.isLocal()                  -> true if the request comes from this computer
--     request.dispatch({ GET = f, ... }) -> handler that picks f by HTTP method (405 otherwise)
--     request.isArray(v)                 -> true for a JSON list ([] or [..]) read by cjson

local cjson = require("cjson")
local response = require("response")    -- also sets cjson's list handling

local M = {}

-- Decode the request body as JSON. A big body may have been written to a temporary
-- file by nginx (client_body_buffer_size); it is read from there.
function M.jsonBody()
    ngx.req.read_body()
    local body = ngx.req.get_body_data()
    if not body then
        local file = ngx.req.get_body_file()
        if file then
            local f = io.open(file, "rb")
            if f then
                body = f:read("*a")
                f:close()
            end
        end
    end
    if not body or body == "" then
        return { error = "Request body is empty" }
    end
    local ok, data = pcall(cjson.decode, body)
    if not ok then
        return { error = "Invalid JSON in request body" }
    end
    return { data = data }
end

-- true for a list decoded by cjson (decode_array_with_array_mt marks every [] and [..])
function M.isArray(v)
    return type(v) == "table" and getmetatable(v) == cjson.array_mt
end

-- Is s valid UTF-8? (JavaScript's decodeURIComponent refuses invalid UTF-8 too)
local function validUtf8(s)
    local i, n = 1, #s
    while i <= n do
        local c = s:byte(i)
        local len
        if c < 0x80 then len = 1
        elseif c >= 0xC2 and c <= 0xDF then len = 2
        elseif c >= 0xE0 and c <= 0xEF then len = 3
        elseif c >= 0xF0 and c <= 0xF4 then len = 4
        else return false end
        for j = i + 1, i + len - 1 do
            local cc = s:byte(j)
            if not cc or cc < 0x80 or cc > 0xBF then return false end
        end
        if len == 3 then
            local c2 = s:byte(i + 1)
            if (c == 0xE0 and c2 < 0xA0) or (c == 0xED and c2 > 0x9F) then return false end
        elseif len == 4 then
            local c2 = s:byte(i + 1)
            if (c == 0xF0 and c2 < 0x90) or (c == 0xF4 and c2 > 0x8F) then return false end
        end
        i = i + len
    end
    return true
end

-- Same as JavaScript's decodeURIComponent: %XX -> byte, "+" stays "+", nil if malformed
local function decodeComponent(s)
    if s:find("%%[^%x]") or s:find("%%%x[^%x]") or s:find("%%%x?$") then
        return nil
    end
    local decoded = s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    if not validUtf8(decoded) then return nil end
    return decoded
end

-- Tiddler title from the RAW url path, e.g. "/api/tiddlers/a%2Fb" -> "a/b".
-- The raw path (ngx.var.request_uri) keeps an encoded "/" (%2F) inside the title intact;
-- ngx.var.uri would already be decoded and normalised by nginx.
function M.titleFromUri(prefix)
    local raw = (ngx.var.request_uri or ""):match("^[^?#]*") or ""
    if raw:sub(1, #prefix) ~= prefix then return nil end
    local encoded = raw:sub(#prefix + 1)
    if encoded == "" then return nil end
    return decodeComponent(encoded)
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

return M
