-- make_wiki_base - build html/wiki/base.html, the EMPTY TiddlyWiki Classic file that the
-- server turns into the users' ready-made wiki (GET /wiki/download, step 14c).
--
-- Takes any TiddlyWiki Classic file and keeps only the tiddlers named with --keep (normally
-- the helper plugins); everything else in its store (your own tiddlers, the remote storage
-- plugin) is removed. The server adds the current plugin, the server address and the
-- tiddlers from html/wiki/tiddlers/ at every download.
--
-- Usage (WSL or the server, inside openresty-server):
--     resty tools/make_wiki_base.lua <source wiki.html> html/wiki/base.html [--keep A,B]
-- Default --keep: ContinuousSavingPlugin,SearchOptionsPlugin
-- (Plain Lua 5.1 / LuaJIT: "luajit tools/make_wiki_base.lua ..." works too.)
--
-- Run it only when the TiddlyWiki core or a helper plugin should change.

local START = '<div id="storeArea">'
local END = "<!--POST-STOREAREA-->"

local function die(msg)
    io.stderr:write("ERROR: " .. msg .. "\n")
    os.exit(1)
end

-- arguments
local source, target
local keepArg = "ContinuousSavingPlugin,SearchOptionsPlugin"
local i = 1
while arg[i] do
    if arg[i] == "--keep" then
        keepArg = arg[i + 1] or die("--keep needs a comma-separated list of titles")
        i = i + 2
    elseif not source then
        source = arg[i]; i = i + 1
    elseif not target then
        target = arg[i]; i = i + 1
    else
        die("too many arguments: " .. arg[i])
    end
end
if not source or not target then
    die("usage: resty tools/make_wiki_base.lua <source wiki.html> <target base.html> [--keep A,B]")
end

local keep, keepList = {}, {}
for title in keepArg:gmatch("[^,]+") do
    title = title:match("^%s*(.-)%s*$")
    if title ~= "" then keep[title] = true; keepList[#keepList + 1] = title end
end

-- read the source
local f = io.open(source, "rb") or die("cannot read " .. source)
local s = f:read("*a")
f:close()

local i0 = s:find(START, 1, true)
local j0 = s:find(END, 1, true)
if not i0 or not j0 or j0 < i0 then die("no TiddlyWiki Classic store area in " .. source) end
local area = s:sub(i0 + #START, j0 - 1)

-- every tiddler: <div title="..." ...>\n<pre>...</pre>\n</div>
-- (the text inside <pre> is HTML-escaped, so it never contains a literal "</pre>")
local kept, found, total = {}, {}, 0
local pos = 1
while true do
    local a, b, title = area:find('<div title="([^"]*)"[^>]*>%s*<pre>', pos)
    if not a then break end
    local _, preEnd = area:find("</pre>", b + 1, true)
    if not preEnd then die("unclosed <pre> in tiddler " .. title) end
    local _, divEnd = area:find("^%s*</div>", preEnd + 1)
    if not divEnd then die("no </div> after tiddler " .. title) end
    total = total + 1
    found[title] = true
    if keep[title] then kept[#kept + 1] = area:sub(a, divEnd) end
    pos = divEnd + 1
end

local missing = {}
for _, title in ipairs(keepList) do
    if not found[title] then missing[#missing + 1] = title end
end
if #missing > 0 then die("not found in the source: " .. table.concat(missing, ", ")) end

-- everything between START and END is replaced, including the store area's own "</div>"
local out = s:sub(1, i0 - 1) .. START .. "\n" .. table.concat(kept, "\n") ..
    (#kept > 0 and "\n" or "") .. "</div>\n" .. s:sub(j0)

local o = io.open(target, "wb") or die("cannot write " .. target)
o:write(out)
o:close()
print(string.format("OK: %s - kept %s; removed %d other tiddlers",
    target, table.concat(keepList, ", "), total - #kept))
