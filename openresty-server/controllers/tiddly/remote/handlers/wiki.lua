-- GET /wiki/download - the ready-made wiki file for users (step 14c)
--
-- Builds a TiddlyWiki Classic file at every download from:
--   html/wiki/base.html                 the wiki every user starts from (TiddlyWiki core +
--                                       the company's plugins). The server's own file:
--                                       update_server.sh keeps it
--   html/wiki/zzz_RemoteStoragePlugin.js the CURRENT plugin -> tiddler zzz_RemoteStoragePlugin
--   the server address                  -> tiddler RemoteStorageServerUrl (plugin 1.16+ uses it,
--                                          so users never type the Server URL)
--   html/wiki/tiddlers/*.tid             starter tiddlers (Welcome, SiteTitle, ...);
--                                        %%SERVER_URL%% in their text becomes the address.
--                                        A title that base.html already has is skipped
-- Every title is in the file once. If base.html was saved from a downloaded wiki it has an
-- old copy of the plugin and the address: they are left out (TiddlyWiki would use the LAST
-- copy, so the old one would win).
-- and sends it as an attachment (WIKI_FILE_NAME, default Muhoort-Wiki.html).
--
-- The server address is PUBLIC_SERVER_URL from .env (written by setup_tailscale.sh), or else
-- the address the browser used for this download (http://<Host header>). No login is needed:
-- the file holds no secrets, and only tailnet members can reach the server at all.
-- The page html/wiki/index.html (served by nginx at /wiki/) links here.

local response = require("response")
local settings = require("settings")
local log = require("log_helper")

local M = {}

local START = '<div id="storeArea">'
local URL_TIDDLER = "RemoteStorageServerUrl"

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

-- Same escaping as TiddlyWiki's String.prototype.htmlEncode
local function htmlEncode(s)
    return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end

local function tiddlerDiv(title, text, tags, stamp)
    local attrs = 'title="' .. htmlEncode(title) .. '" creator="server" modifier="server" created="' ..
        stamp .. '" modified="' .. stamp .. '"'
    if tags and tags ~= "" then attrs = attrs .. ' tags="' .. htmlEncode(tags) .. '"' end
    return "<div " .. attrs .. ' changecount="1">\n<pre>' .. htmlEncode(text) .. "</pre>\n</div>\n"
end

local function divStart(title)
    return '<div title="' .. htmlEncode(title) .. '"'
end

-- base without the tiddler (every copy of it) in its store area
local function dropTiddler(base, title)
    local from = select(2, base:find(START, 1, true)) + 1
    while true do
        local a = base:find(divStart(title), from, true)
        local stop = base:find("<!--POST-STOREAREA-->", from, true) or #base + 1
        if not a or a > stop then return base end
        -- the text inside <pre> is HTML-escaped, so the first "</pre>" ends the tiddler
        local _, preEnd = base:find("</pre>", a, true)
        local _, divEnd = base:find("^%s*</div>\r?\n?", (preEnd or #base) + 1)
        if not divEnd then return base end
        base = base:sub(1, a - 1) .. base:sub(divEnd + 1)
        from = a
    end
end

local function hasTiddler(base, title)
    local from = select(2, base:find(START, 1, true)) + 1
    local a = base:find(divStart(title), from, true)
    local stop = base:find("<!--POST-STOREAREA-->", from, true) or #base + 1
    return a ~= nil and a < stop
end

-- The address the users' wikis talk to (no trailing slash), or nil, reason
function M.serverUrl()
    local fixed = settings.get("PUBLIC_SERVER_URL")
    if fixed and fixed ~= "" then
        fixed = fixed:gsub("/+$", "")
        if fixed:match("^https?://[%w%.%-]+:?%d*$") then return fixed end
        return nil, "PUBLIC_SERVER_URL in .env is not an address like http://name:8080"
    end
    local host = ngx.var.http_host or ""
    if host:match("^[%w%.%-]+:?%d*$") or host:match("^%[[%x:]+%]:?%d*$") then
        return ngx.var.scheme .. "://" .. host
    end
    return nil, "the request has no usable Host header"
end

-- "title: X" / "tags: a b" header lines, an empty line, then the text
local function parseTid(data)
    data = data:gsub("\r\n", "\n")
    local head, text = data:match("^(.-)\n\n(.*)$")
    if not head then return nil end
    local fields = {}
    for line in (head .. "\n"):gmatch("([^\n]*)\n") do
        local k, v = line:match("^([%w%.%-_]+):%s*(.-)%s*$")
        if k then fields[k:lower()] = v end
    end
    if not fields.title or fields.title == "" then return nil end
    return fields.title, (text:gsub("\n+$", "")), fields.tags or ""
end

local function tidFiles(dir)
    local list = {}
    local p = io.popen('ls -1 "' .. dir .. '" 2>/dev/null')
    if not p then return list end
    for name in p:lines() do
        if name:match("^[%w%._%-]+%.tid$") then list[#list + 1] = name end
    end
    p:close()
    table.sort(list)
    return list
end

function M.download(path)
    local dir = ngx.config.prefix() .. "html/wiki/"
    local base = readFile(dir .. "base.html")
    local plugin = readFile(dir .. "zzz_RemoteStoragePlugin.js")
    if not base or not plugin then
        ngx.log(ngx.ERR, log.build_context(), "WIKI: html/wiki/base.html or zzz_RemoteStoragePlugin.js missing")
        return response.error(500, "The wiki file is not available on this server (files missing)")
    end
    if not base:find(START, 1, true) then
        return response.error(500, "html/wiki/base.html is not a TiddlyWiki Classic file")
    end
    local url, why = M.serverUrl()
    if not url then return response.error(500, "Cannot build the wiki file: " .. why) end

    base = dropTiddler(dropTiddler(base, "zzz_RemoteStoragePlugin"), URL_TIDDLER)
    local stamp = os.date("!%Y%m%d%H%M")
    local parts = {
        tiddlerDiv("zzz_RemoteStoragePlugin", plugin, "systemConfig", stamp),
        tiddlerDiv(URL_TIDDLER, url, "excludeLists excludeSearch", stamp),
    }
    local seen = { zzz_RemoteStoragePlugin = true, [URL_TIDDLER] = true }
    for _, name in ipairs(tidFiles(dir .. "tiddlers")) do
        local title, text, tags = parseTid(readFile(dir .. "tiddlers/" .. name) or "")
        if title and not seen[title] and not hasTiddler(base, title) then
            seen[title] = true
            text = text:gsub("%%%%SERVER_URL%%%%", (url:gsub("%%", "%%%%")))
            parts[#parts + 1] = tiddlerDiv(title, text, tags, stamp)
        elseif not title then
            ngx.log(ngx.WARN, log.build_context(), "WIKI: skipped ", name, " (no 'title:' line + empty line)")
        end
    end

    -- insert right after <div id="storeArea"> (and its line break)
    local _, after = base:find(START, 1, true)
    if base:sub(after + 1, after + 1) == "\n" then after = after + 1 end
    local body = base:sub(1, after) .. table.concat(parts) .. base:sub(after + 1)

    local fileName = settings.get("WIKI_FILE_NAME")
    if not fileName:match("^[%w%._%-]+%.html?$") then fileName = "Muhoort-Wiki.html" end
    ngx.header["Content-Type"] = "text/html; charset=utf-8"
    ngx.header["Content-Disposition"] = 'attachment; filename="' .. fileName .. '"'
    ngx.header["Cache-Control"] = "no-store"
    ngx.log(ngx.NOTICE, log.build_context(), "WIKI: downloaded (server address ", url, ")")
    ngx.print(body)
    return ngx.exit(200)
end

return M
