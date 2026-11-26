-- acl - who may access which tiddler (all permission rules in one place)
-- Node counterpart: access-server/lib/acl.js (same rules, same messages)
--
-- THE RULE
--   A user may see / open / search / save / delete a tiddler if they share at least one
--   group with it. Administrators may access everything. A tiddler with NO group is
--   admin-only (UNGROUPED_POLICY=admin, the default) or visible to every logged-in user
--   (UNGROUPED_POLICY=everyone).
-- Groups of a tiddler are written ONLY by the server (handlers/tiddlers.lua).
-- Ownership: the owner (who first stored it) and administrators may change its groups
-- and delete it; other group members may read and edit it.
--
-- user = ngx.ctx.user from auth.lua: { username, groups, groupSet, defaultGroup, isAdmin }
-- tiddler = anything with .groups (list) and .owner

local settings = require("settings")
local users = require("users")

local M = {}

function M.tiddlerGroups(tiddler)
    return tiddler and type(tiddler.groups) == "table" and tiddler.groups or {}
end

local function isMember(user, group)
    return user ~= nil and user.groupSet ~= nil and user.groupSet[group] == true
end
M.isMember = isMember

-- May this user access this tiddler (a stored tiddler, or a list entry with .groups)?
function M.canAccess(user, tiddler)
    if not user or not tiddler then return false end
    if user.isAdmin then return true end
    local groups = M.tiddlerGroups(tiddler)
    if #groups == 0 then
        return settings.get("UNGROUPED_POLICY") == "everyone"
    end
    for _, g in ipairs(groups) do
        if isMember(user, g) then return true end
    end
    return false
end

local function contains(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

-- Clean a list of group names from a request: lower case, valid names, no duplicates
function M.cleanGroups(list)
    local result = {}
    if type(list) ~= "table" then return result end
    for _, g in ipairs(list) do
        local name = type(g) == "string" and users.normalizeName(g) or ""
        if name ~= "" and not users.checkGroupName(name) and not contains(result, name) then
            result[#result + 1] = name
        end
    end
    return result
end

-- Groups for a NEW tiddler created by this user.
--   admin : exactly what was requested (may be {} = admin-only)
--   others: the requested groups the user belongs to; if none, the user's default group
--           (or first group). {} means the user is in no group.
function M.groupsForNew(user, requested)
    local wanted = M.cleanGroups(requested)
    if user.isAdmin then return wanted end
    local allowed = {}
    for _, g in ipairs(wanted) do
        if isMember(user, g) then allowed[#allowed + 1] = g end
    end
    if #allowed > 0 then return allowed end
    if user.defaultGroup and isMember(user, user.defaultGroup) then return { user.defaultGroup } end
    for _, g in ipairs(user.groups or {}) do
        if isMember(user, g) then return { g } end
    end
    return {}
end

-- ---- Ownership ----------------------------------------------------------------

function M.isOwner(user, tiddler)
    return user ~= nil and tiddler ~= nil and type(tiddler.owner) == "string" and tiddler.owner == user.username
end

-- May this user delete it? Owner or administrator. nil if allowed, else { status, error }.
function M.deleteProblem(user, tiddler)
    if user.isAdmin or M.isOwner(user, tiddler) then return nil end
    if type(tiddler.owner) == "string" then
        return { status = 403, error = 'Only the owner ("' .. tiddler.owner .. '") or an administrator can delete this tiddler' }
    end
    return { status = 403, error = "Only an administrator can delete this tiddler (it has no owner)" }
end

-- New groups for an EXISTING tiddler, requested by user.
--   admin : exactly the requested (valid) groups, {} allowed (= admin-only)
--   owner : the requested groups must all be the owner's own groups; groups the owner is
--           NOT in that the tiddler already has are kept. At least one group must remain.
--   others: refused.
-- Returns { groups = ... } or { status = ..., error = ... }.
function M.groupsForChange(user, tiddler, requested)
    local wanted = M.cleanGroups(requested)
    if user.isAdmin then return { groups = wanted } end
    if not M.isOwner(user, tiddler) then
        return { status = 403, error = "Only the owner or an administrator can change the groups of this tiddler" }
    end
    local notMine = {}
    for _, g in ipairs(wanted) do
        if not isMember(user, g) then notMine[#notMine + 1] = g end
    end
    if #notMine > 0 then
        return { status = 400, error = "You can only choose groups you are a member of (not: " .. table.concat(notMine, ", ") .. ")" }
    end
    local groups = {}
    for _, g in ipairs(wanted) do groups[#groups + 1] = g end
    for _, g in ipairs(M.tiddlerGroups(tiddler)) do
        if not isMember(user, g) and not contains(groups, g) then groups[#groups + 1] = g end
    end
    if #groups == 0 then return { status = 400, error = "Choose at least one group" } end
    return { groups = groups }
end

function M.sameGroups(a, b)
    local x, y = M.cleanGroups(a), M.cleanGroups(b)
    if #x ~= #y then return false end
    table.sort(x)
    table.sort(y)
    for i = 1, #x do
        if x[i] ~= y[i] then return false end
    end
    return true
end

-- ---- Which group NAMES a user may see -------------------------------------------
-- Administrators see every group. Others see a group's name only if they are a member or
-- the group is public. Only changes what is SHOWN; access is decided by canAccess.
--   groupDefs: users.groupDefs(), read once per request by the caller
function M.canSeeGroup(user, group, groupDefs)
    if not user then return false end
    if user.isAdmin or isMember(user, group) then return true end
    local def = groupDefs and groupDefs[group]
    return def ~= nil and users.groupVisibility(def) == "public"
end

function M.visibleGroups(user, groups, groupDefs)
    local result = {}
    for _, g in ipairs(groups or {}) do
        if M.canSeeGroup(user, g, groupDefs) then result[#result + 1] = g end
    end
    return result
end

return M
