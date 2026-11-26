-- "My access" endpoints for the logged-in user
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/account.js
--
--   GET /api/me/access          -> DATA: {
--                                    username, isAdmin, groups, defaultGroup,
--                                    owned:      [ {title, groups, modified} ],         tiddlers this user owns
--                                    accessible: [ {title, groups, owner, modified} ],  tiddlers this user can open
--                                    counts:     { owned, accessible }
--                                  }
--   PUT /api/me/tiddler-groups  {title, groups: [...]}
--                               -> change the groups of ONE tiddler the user owns
--                                  (administrators: any tiddler). Same rules as a PUT with
--                                  "groups" (acl.groupsForChange), without sending the text.
--
-- Group names: a normal user only sees their own groups and public groups in these
-- replies (acl.visibleGroups).

local cjson = require("cjson")
local log = require("log_helper")
local request = require("request")
local response = require("response")
local storage = require("storage")
local users = require("users")
local acl = require("acl")

local M = {}

function M.access(path)
    local user = ngx.ctx.user
    local record = users.getUser(user.username)
    local defs = users.groupDefs()
    local function shown(t)
        return response.array(acl.visibleGroups(user, acl.tiddlerGroups(t), defs))
    end
    local owned, accessible = response.array({}), response.array({})
    for _, t in ipairs(storage.listAll(false)) do        -- ordered by title
        if acl.canAccess(user, t) then
            if acl.isOwner(user, t) then
                owned[#owned + 1] = { title = t.title, groups = shown(t), modified = t.modified or cjson.null }
            end
            accessible[#accessible + 1] = { title = t.title, groups = shown(t), owner = t.owner or cjson.null,
                modified = t.modified or cjson.null }
        end
    end
    return response.success({
        username = user.username,
        isAdmin = user.isAdmin,
        groups = response.array(user.groups),
        defaultGroup = record and record.defaultGroup or cjson.null,
        owned = owned,
        accessible = accessible,
        counts = { owned = #owned, accessible = #accessible },
    })
end

function M.setMyTiddlerGroups(path)
    local user = ngx.ctx.user
    local body = request.jsonBody()
    if body.error then return response.error(400, body.error) end
    local b = type(body.data) == "table" and body.data or {}
    if type(b.title) ~= "string" or b.title == "" then return response.error(400, "title is required") end
    local okList = request.isArray(b.groups)
    if okList then
        for _, g in ipairs(b.groups) do
            if type(g) ~= "string" then okList = false end
        end
    end
    if not okList then return response.error(400, "groups must be a list of group names") end
    local tiddler = storage.get(b.title)
    if not tiddler or not acl.canAccess(user, tiddler) then return response.error(404, "Tiddler not found") end

    local change = acl.groupsForChange(user, tiddler, b.groups)
    if change.error then return response.error(change.status, change.error) end
    local unknown = users.unknownGroups(change.groups)
    if #unknown > 0 then
        return response.error(400, "Unknown group: " .. table.concat(unknown, ", ") .. " (create it first)")
    end
    storage.setGroups(b.title, change.groups)
    ngx.log(ngx.NOTICE, log.build_context(), "GROUPS ", user.username, ': "', b.title, '" -> [', table.concat(change.groups, ","), "]")
    return response.success({ title = b.title, groups = response.array(acl.visibleGroups(user, change.groups, users.groupDefs())) })
end

return M
