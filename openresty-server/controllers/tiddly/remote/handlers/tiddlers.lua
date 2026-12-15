-- Tiddler endpoints - with group access control and ownership
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/tiddlers.js
--
--   GET    /api/tiddlers          list   -> DATA: [ {title, modified, modifier, tags, groups, owner} ]  (only allowed ones)
--   GET    /api/tiddlers/<title>  get    -> DATA: the tiddler (with groups, owner)
--   PUT    /api/tiddlers/<title>  put    -> DATA: { success: true, tiddler }
--
-- Edit conflicts (step 10a): every tiddler has a "revision" (1 when stored, +1 on every
-- save). A PUT that sends the revision it started from is refused with 409 if someone
-- else saved in between - DATA: { conflict: true, revision, modified, modifier } - so
-- nobody overwrites another person's changes without knowing. A PUT without "revision"
-- (older plugins) saves as before (the last save wins).
--   DELETE /api/tiddlers/<title>  remove -> DATA: { success: true }
--
-- Every rule comes from acl.lua. A tiddler the user may not access is answered exactly
-- like a missing one (404 "Tiddler not found"), so nobody can find out that it exists.
-- Ownership: the user who first stores a tiddler becomes its owner (set here, never taken
-- from the request). Group members may read and edit it; only the owner or an
-- administrator may change its groups or delete it.
-- Signed edits: the server sets "modifier" (the logged-in user) and "creator" (who first
-- stored it) on every save; names sent by the wiki are ignored.
-- Group names in replies: a normal user only sees the groups they are in and public
-- groups (acl.visibleGroups). The database keeps all groups.

local cjson = require("cjson")
local request = require("request")
local response = require("response")
local storage = require("storage")
local acl = require("acl")
local users = require("users")

local M = {}

local PREFIX = "/api/tiddlers/"
local NOT_FOUND = "Tiddler not found"

local function ownerValue(t)
    return t.owner or cjson.null
end

-- List without the text, so the list stays small. Only tiddlers this user may access.
function M.list(path)
    local user = ngx.ctx.user
    local defs = users.groupDefs()
    local items = response.array({})
    for _, t in ipairs(storage.listAll(false)) do
        if acl.canAccess(user, t) then
            items[#items + 1] = {
                title = t.title,
                modified = t.modified,
                modifier = t.modifier,
                tags = t.tags,
                groups = response.array(acl.visibleGroups(user, acl.tiddlerGroups(t), defs)),
                owner = ownerValue(t),
                revision = t.revision,
            }
        end
    end
    return response.success(items)
end

function M.get(path)
    local user = ngx.ctx.user
    local title = request.titleFromUri(PREFIX)
    if not storage.validTitle(title) then
        return response.error(400, "Invalid tiddler title")
    end
    local t = storage.get(title)
    if not t or not acl.canAccess(user, t) then
        return response.error(404, NOT_FOUND)
    end
    t.groups = response.array(acl.visibleGroups(user, acl.tiddlerGroups(t), users.groupDefs()))
    t.owner = ownerValue(t)
    return response.success(t)
end

function M.put(path)
    local user = ngx.ctx.user
    local title = request.titleFromUri(PREFIX)
    if not storage.validTitle(title) then
        return response.error(400, "Invalid tiddler title")
    end
    local body = request.jsonBody()
    if body.error then
        return response.error(400, body.error)
    end
    local tiddler = body.data
    if type(tiddler) ~= "table" or request.isArray(tiddler) then
        return response.error(400, "Tiddler must be a JSON object")
    end

    -- Groups and owner are decided HERE, never taken as-is from the request
    local requestedGroups = request.isArray(tiddler.groups) and tiddler.groups or nil
    tiddler.groups = nil
    tiddler.owner = nil
    -- The revision the editor started from (optional; for edit-conflict detection)
    local expectedRevision = tonumber(tiddler.revision)
    tiddler.revision = nil

    local groups, owner
    local existing = storage.get(title)
    if existing then
        -- Updating: only if allowed
        if not acl.canAccess(user, existing) then
            return response.error(404, NOT_FOUND)
        end
        owner = existing.owner
        if requestedGroups ~= nil and not acl.sameGroups(requestedGroups, acl.tiddlerGroups(existing)) then
            -- A group change: owner or administrator only (acl.lua)
            local change = acl.groupsForChange(user, existing, requestedGroups)
            if change.error then return response.error(change.status, change.error) end
            groups = change.groups
        else
            groups = acl.tiddlerGroups(existing)
        end
    else
        -- Creating: groups chosen by the creator among their own groups, else their default
        -- group (administrators: what they asked for, may be none = admin-only)
        groups = acl.groupsForNew(user, requestedGroups)
        if not user.isAdmin and #groups == 0 then
            return response.error(403,
                "You are not a member of any group, so you cannot store tiddlers on the server. Ask an administrator.")
        end
        owner = user.username
    end

    -- Groups must exist (the database refuses unknown ones)
    local unknown = users.unknownGroups(groups)
    if #unknown > 0 then
        return response.error(400, "Unknown group(s): " .. table.concat(unknown, ", "))
    end

    -- Same rules as remote-server-example: title from the URL, default modified/modifier
    tiddler.title = title
    if type(tiddler.modified) ~= "string" or tiddler.modified == "" then
        tiddler.modified = os.date("!%Y-%m-%dT%H:%M:%S") .. string.format(".%03dZ", math.floor((ngx.now() % 1) * 1000))
    end
    -- Signed by the server: the modifier is always the logged-in user, the creator the user
    -- who first stored it. Names sent by the wiki are ignored, so "changed by" on a shared
    -- tiddler cannot be faked.
    tiddler.modifier = user.username
    if existing then
        tiddler.creator = type(existing.creator) == "string" and existing.creator or existing.owner
    else
        tiddler.creator = user.username
    end

    local revision, current = storage.put(tiddler, groups, owner, existing and expectedRevision or nil)
    if not revision then
        return response.sendResponse(409, {
            conflict = true,
            revision = tonumber(current.revision),
            modified = current.modified,
            modifier = current.modifier,
        }, nil, "This tiddler was changed by " .. tostring(current.modifier or "someone else") ..
            " since you opened it (now revision " .. tostring(current.revision) .. "). Reload it before saving, or your changes would overwrite theirs.")
    end

    tiddler.revision = revision
    tiddler.owner = owner or cjson.null
    tiddler.groups = response.array(acl.visibleGroups(user, groups, users.groupDefs()))
    return response.success({ success = true, tiddler = tiddler })
end

function M.remove(path)
    local user = ngx.ctx.user
    local title = request.titleFromUri(PREFIX)
    if not storage.validTitle(title) then
        return response.error(400, "Invalid tiddler title")
    end
    local existing = storage.get(title)
    if not existing or not acl.canAccess(user, existing) then
        return response.error(404, NOT_FOUND)
    end
    local problem = acl.deleteProblem(user, existing)
    if problem then return response.error(problem.status, problem.error) end
    if not storage.remove(title) then
        return response.error(404, NOT_FOUND)
    end
    return response.success({ success = true })
end

return M
