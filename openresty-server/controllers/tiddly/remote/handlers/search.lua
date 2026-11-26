-- GET /api/search?q=<text> - same simple search as the Node server, limited to the
-- tiddlers this user may access.
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/search.js
--
-- Case-insensitive plain-text match in title + text + tags. PostgreSQL does the matching
-- (lower() also handles non-English letters; position() treats the text literally, so
-- characters like % or _ in the search have no special meaning).
-- DATA: [ {title, modified, modifier, tags, snippet (first 200 characters)} ]
--
-- The access check comes BEFORE a result is added, so a hidden tiddler can never appear
-- in the results or leak through its snippet.

local request = require("request")
local response = require("response")
local db = require("db")
local acl = require("acl")

local M = {}

local SEARCH_SQL = [[
SELECT t.title, t.modified, t.modifier, t.tags, left(t.text, 200) AS snippet,
       COALESCE((SELECT json_agg(g.group_name ORDER BY g.position, g.group_name)
                 FROM tiddler_groups g WHERE g.title = t.title), '[]'::json) AS groups
FROM tiddlers t
WHERE position(lower($1) IN lower(t.title || ' ' || t.text || ' ' ||
      COALESCE((SELECT string_agg(tag, ' ') FROM jsonb_array_elements_text(t.tags) AS tag), ''))) > 0
ORDER BY t.title
]]

function M.handle(path)
    local user = ngx.ctx.user
    local results = response.array({})
    for _, row in ipairs(db.mustQuery(SEARCH_SQL, request.query("q"))) do
        local t = { groups = row.groups }
        if acl.canAccess(user, t) then
            results[#results + 1] = {
                title = row.title,
                modified = row.modified,      -- left out when not set, as on the Node server
                modifier = row.modifier,
                tags = response.array(type(row.tags) == "table" and row.tags or {}),
                snippet = row.snippet or "",
            }
        end
    end
    return response.success(results)
end

return M
