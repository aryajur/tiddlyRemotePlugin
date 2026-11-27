-- storage - tiddlers in PostgreSQL (tables tiddlers, tiddler_groups)
-- Node counterpart: access-server/lib/storage.js (one JSON file per tiddler)
--
--     storage.validTitle(title)    -> true / false
--     storage.get(title)           -> the tiddler (all its properties + groups + owner) or nil
--     storage.listAll(withText)    -> every tiddler, ordered by title (text only if asked)
--     storage.put(tiddler, groups, owner, expectedRevision)
--                                  -> new revision, or nil + the current tiddler row when
--                                     expectedRevision was given and the stored one differs
--                                     (someone else saved in between - step 10a)
--     storage.setGroups(title, groups) / storage.setOwner(title, owner)   (admin, My access)
--     storage.remove(title)        -> true if deleted, false if it did not exist
--
-- A tiddler keeps every property the plugin sent, as the Node file did:
--   title, text, tags (list), fields (object), created, modified, modifier -> own columns
--   anything else (or a known property with an unusual type)              -> "extra" (jsonb)
-- groups (ordered) and owner are kept separately and set only by the server.
-- Unlike file storage, titles like "x/y" and "x_y" are two different tiddlers.

local cjson = require("cjson")
local db = require("db")
local request = require("request")
local response = require("response")

local M = {}

-- Same rule as the Node server: not empty, not "." or ".."
function M.validTitle(title)
    return type(title) == "string" and title ~= "" and title ~= "." and title ~= ".."
end

local COLUMNS = [[
SELECT t.title, t.text, t.tags, t.fields, t.created, t.modified, t.modifier, t.extra, t.owner, t.revision,
       COALESCE((SELECT json_agg(g.group_name ORDER BY g.position, g.group_name)
                 FROM tiddler_groups g WHERE g.title = t.title), '[]'::json) AS groups
]]

-- A database row -> the tiddler object, as the Node server kept it in its file
local function toTiddler(row, withText)
    local t = {}
    t.title = row.title
    if withText ~= false then t.text = row.text end
    t.tags = response.array(type(row.tags) == "table" and row.tags or {})
    t.fields = type(row.fields) == "table" and row.fields or {}       -- an empty one is written as {}
    if row.created ~= nil then t.created = row.created end
    if row.modified ~= nil then t.modified = row.modified end
    if row.modifier ~= nil then t.modifier = row.modifier end
    -- properties of unusual type were kept in extra under their own name: they win
    if type(row.extra) == "table" then
        for k, v in pairs(row.extra) do t[k] = v end
    end
    t.owner = row.owner                       -- nil = no owner
    t.revision = tonumber(row.revision)       -- 1 when stored, +1 on every save of the content
    t.groups = response.array(type(row.groups) == "table" and row.groups or {})
    return t
end

function M.get(title)
    local row = db.mustQueryOne(COLUMNS .. " FROM tiddlers t WHERE t.title = $1", title)
    return row and toTiddler(row, true) or nil
end

function M.listAll(withText)
    local cols = withText and COLUMNS or COLUMNS:gsub("t%.text, ", "")
    local result = {}
    for _, row in ipairs(db.mustQuery(cols .. " FROM tiddlers t ORDER BY t.title")) do
        result[#result + 1] = toTiddler(row, withText)
    end
    return result
end

-- Split a tiddler object into the columns and "extra"
local function split(tiddler)
    local c = { extra = {} }
    for k, v in pairs(tiddler) do
        if k == "title" or k == "groups" or k == "owner" or k == "revision" then
            -- set by the server
        elseif k == "text" and type(v) == "string" then c.text = v
        elseif k == "tags" and request.isArray(v) then c.tags = v
        elseif k == "fields" and type(v) == "table" and not request.isArray(v) then c.fields = v
        elseif (k == "created" or k == "modified" or k == "modifier") and type(v) == "string" then c[k] = v
        else c.extra[k] = v
        end
    end
    return c
end

-- Store the tiddler with these groups (ordered list) and owner (username or nil).
-- One transaction: the tiddler and its groups change together or not at all.
function M.put(tiddler, groups, owner, expectedRevision)
    local c = split(tiddler)
    local newRevision, conflict
    local ok, err = db.transaction(function(q)
        if expectedRevision ~= nil then
            -- Lock the row, then compare: nobody can save in between (edit-conflict detection)
            local cur, ce = q("SELECT revision, modified, modifier FROM tiddlers WHERE title = $1 FOR UPDATE", tiddler.title)
            if not cur then error(ce, 0) end
            if cur[1] and tonumber(cur[1].revision) ~= expectedRevision then
                conflict = cur[1]
                return false
            end
        end
        local r, e = q([[
INSERT INTO tiddlers (title, text, tags, fields, created, modified, modifier, extra, owner)
VALUES ($1, $2, $3::jsonb, $4::jsonb, $5, $6, $7, $8::jsonb, $9)
ON CONFLICT (title) DO UPDATE SET
    text = EXCLUDED.text, tags = EXCLUDED.tags, fields = EXCLUDED.fields,
    created = EXCLUDED.created, modified = EXCLUDED.modified, modifier = EXCLUDED.modifier,
    extra = EXCLUDED.extra, owner = EXCLUDED.owner,
    revision = tiddlers.revision + 1, updated_at = now()
RETURNING revision]],
            tiddler.title, c.text or "",
            cjson.encode(c.tags or response.array({})),
            next(c.fields or {}) and cjson.encode(c.fields) or "{}",
            c.created, c.modified, c.modifier,
            next(c.extra) and cjson.encode(c.extra) or "{}",
            owner)
        if not r then error(e, 0) end
        newRevision = tonumber(r[1] and r[1].revision)
        r, e = q("DELETE FROM tiddler_groups WHERE title = $1", tiddler.title)
        if not r then error(e, 0) end
        if #groups > 0 then
            r, e = q([[INSERT INTO tiddler_groups (title, group_name, position)
                SELECT $1, g, ord - 1 FROM jsonb_array_elements_text($2::jsonb) WITH ORDINALITY AS x(g, ord)]],
                tiddler.title, cjson.encode(response.array(groups)))
            if not r then error(e, 0) end
        end
        return true
    end)
    if conflict then return nil, conflict end
    if not ok then error("database: " .. tostring(err), 0) end
    return newRevision
end

-- Only the groups of a tiddler (the text and its revision stay as they are)
function M.setGroups(title, groups)
    local ok, err = db.transaction(function(q)
        local r, e = q("DELETE FROM tiddler_groups WHERE title = $1", title)
        if not r then error(e, 0) end
        if #groups > 0 then
            r, e = q([[INSERT INTO tiddler_groups (title, group_name, position)
                SELECT $1, g, ord - 1 FROM jsonb_array_elements_text($2::jsonb) WITH ORDINALITY AS x(g, ord)]],
                title, cjson.encode(response.array(groups)))
            if not r then error(e, 0) end
        end
        return true
    end)
    if not ok then error("database: " .. tostring(err), 0) end
    return true
end

-- Only the owner of a tiddler (username, or nil = no owner)
function M.setOwner(title, owner)
    db.mustQuery("UPDATE tiddlers SET owner = $2 WHERE title = $1", title, owner)
    return true
end

function M.remove(title)
    local r = db.mustQuery("DELETE FROM tiddlers WHERE title = $1", title)
    return (r.affected_rows or 0) > 0
end

return M
