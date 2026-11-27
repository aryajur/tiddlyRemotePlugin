-- Admin API - administrators only
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/admin.js (same rules,
-- same messages)
--
--   GET    /api/admin/users                 list users (never password hashes)
--   POST   /api/admin/users                 {username, password, groups?, defaultGroup?, isAdmin?}
--   PUT    /api/admin/users/<name>          any of {password, groups, defaultGroup, isAdmin, disabled}
--   DELETE /api/admin/users/<name>
--
--   GET    /api/admin/groups                groups with visibility, number of users, tiddlers
--                                           and waiting join requests
--   POST   /api/admin/groups                {name, description?, visibility?}   (default "private")
--   PUT    /api/admin/groups/<name>         {description?, visibility?}
--   DELETE /api/admin/groups/<name>         refused (409) while in use, unless ?force=true
--
--   GET    /api/admin/tiddlers              every tiddler with groups and owner (?ungrouped=true)
--   PUT    /api/admin/tiddler-groups        {titles: [...], groups: [...], mode: "set"|"add"|"remove"}
--   PUT    /api/admin/tiddler-owner         {titles: [...], owner: "<username>" | null}
--
--   GET    /api/admin/group-requests        join requests, newest first (?status=pending)
--   PUT    /api/admin/group-requests/<id>   {action: "approve" | "reject", reason?}
--
-- Safety rules
--   - There is always at least one active (not disabled) administrator.
--   - Administrators cannot delete, disable or demote THEMSELVES (another admin must).
--   - Groups given for users or tiddlers must exist (create the group first).
--   - Administrators-only groups (visibility "admin") can only have administrators as members.
--   - Deleting or disabling a user, or changing their password, ends their logins.
--   - Every change is logged as  ADMIN <who>: <what>  and kept in the audit_log table.

local cjson = require("cjson")
local log = require("log_helper")
local request = require("request")
local response = require("response")
local db = require("db")
local crypto = require("crypto")
local sessions = require("sessions")
local users = require("users")
local storage = require("storage")
local acl = require("acl")
local requests = require("requests")
local loginlimit = require("loginlimit")

local M = {}

local USERS_PREFIX = "/api/admin/users/"
local GROUPS_PREFIX = "/api/admin/groups/"
local REQUESTS_PREFIX = "/api/admin/group-requests/"

local function audit(text)
    local who = ngx.ctx.user.username
    ngx.log(ngx.NOTICE, log.build_context(), "ADMIN ", who, ": ", text)
    db.query("INSERT INTO audit_log (actor, action) VALUES ($1, $2)", who, text)  -- never fails the request
end

-- JSON body as an object, or nil (error already sent)
local function bodyObject()
    local body = request.jsonBody()
    if body.error then response.error(400, body.error); return nil end
    if type(body.data) ~= "table" or request.isArray(body.data) then
        response.error(400, "Request body must be a JSON object")
        return nil
    end
    return body.data
end

local function contains(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then return true end
    end
    return false
end

local function allStrings(list)
    for _, v in ipairs(list) do
        if type(v) ~= "string" then return false end
    end
    return true
end

-- Validate a groups list from a request. Returns { groups } or { error }
local function validGroups(value)
    if not request.isArray(value) or not allStrings(value) then
        return { error = "groups must be a list of group names" }
    end
    local bad = response.array({})
    for _, g in ipairs(value) do
        local n = users.normalizeName(g)
        if users.checkGroupName(n) then bad[#bad + 1] = n end
    end
    if #bad > 0 then return { error = "Invalid group name: " .. cjson.encode(bad) } end
    local groups = acl.cleanGroups(value)          -- lower case, no duplicates
    local unknown = users.unknownGroups(groups)
    if #unknown > 0 then return { error = "Unknown group: " .. table.concat(unknown, ", ") .. " (create it first)" } end
    return { groups = groups }
end

-- A default group that is one of the groups, else the first group, else nil
local function fixDefault(groups, wanted)
    if wanted and contains(groups, wanted) then return wanted end
    return groups[1]
end

-- Error text if a NON-administrator would be in administrators-only groups, else nil
local function adminGroupProblem(isAdmin, groups)
    if isAdmin then return nil end
    local bad = users.adminOnlyGroups(groups)
    if #bad == 0 then return nil end
    return "Only administrators can be members of " .. table.concat(bad, ", ") ..
        " (administrators-only group" .. (#bad > 1 and "s" or "") .. ")"
end

local function nameFrom(prefix)
    local name = request.titleFromUri(prefix)
    return name and users.normalizeName(name) or ""
end

-- Store a user's groups (in order) on the connection of a transaction
local function writeGroups(q, username, groups)
    local r, e = q("DELETE FROM user_groups WHERE username = $1", username)
    if not r then error(e, 0) end
    if #groups > 0 then
        r, e = q([[INSERT INTO user_groups (username, group_name, position)
            SELECT $1, g, ord - 1 FROM jsonb_array_elements_text($2::jsonb) WITH ORDINALITY AS x(g, ord)]],
            username, cjson.encode(response.array(groups)))
        if not r then error(e, 0) end
    end
end

local function mustTransaction(fn)
    local ok, err = db.transaction(fn)
    if not ok then error("database: " .. tostring(err), 0) end
end

-- ------------------------------------------------------------------ users

function M.listUsers(path)
    return response.success(users.listUsers())
end

function M.createUser(path)
    local b = bodyObject()
    if not b then return true end
    local name = users.normalizeName(b.username)
    local problem = users.checkUsername(name) or users.checkPassword(b.password)
    if problem then return response.error(400, problem) end
    if users.getUser(name) then return response.error(409, 'A user named "' .. name .. '" already exists') end

    local groups = {}
    if b.groups ~= nil then
        local g = validGroups(b.groups)
        if g.error then return response.error(400, g.error) end
        groups = g.groups
    end
    local wantedDefault = (type(b.defaultGroup) == "string" and b.defaultGroup ~= "") and b.defaultGroup:lower() or nil
    if wantedDefault and not contains(groups, wantedDefault) then
        return response.error(400, "defaultGroup must be one of the user's groups")
    end
    local isAdmin = b.isAdmin == true
    local adminProblem = adminGroupProblem(isAdmin, groups)
    if adminProblem then return response.error(400, adminProblem) end

    local hash = crypto.hashPassword(b.password)
    mustTransaction(function(q)
        local r, e = q("INSERT INTO users (username, password_hash, is_admin, default_group) VALUES ($1, $2, $3, $4)",
            name, hash, isAdmin, fixDefault(groups, wantedDefault))
        if not r then error(e, 0) end
        writeGroups(q, name, groups)
        return true
    end)
    audit('created user "' .. name .. '"' .. (isAdmin and " (administrator)" or "") .. " groups [" .. table.concat(groups, ",") .. "]")
    return response.success({ user = users.publicUser(users.getUser(name)) })
end

function M.updateUser(path)
    local name = nameFrom(USERS_PREFIX)
    local u = users.getUser(name)
    if not u then return response.error(404, 'No user named "' .. name .. '"') end
    local b = bodyObject()
    if not b then return true end
    local self = name == ngx.ctx.user.username
    local changes = {}

    if b.isAdmin ~= nil and type(b.isAdmin) ~= "boolean" then return response.error(400, "isAdmin must be true or false") end
    if b.disabled ~= nil and type(b.disabled) ~= "boolean" then return response.error(400, "disabled must be true or false") end

    local demoting = b.isAdmin == false and u.isAdmin
    local disabling = b.disabled == true and not u.disabled
    if self and (demoting or disabling) then
        return response.error(400, "You cannot " .. (demoting and "remove your own administrator rights" or "disable your own account") ..
            ". Ask another administrator.")
    end
    if (demoting or disabling) and users.wouldRemoveLastAdmin(u) then
        return response.error(409, '"' .. name .. '" is the last active administrator and must stay one')
    end

    if b.password ~= nil then
        local p = users.checkPassword(b.password)
        if p then return response.error(400, p) end
    end
    local groups = u.groups or {}
    if b.groups ~= nil then
        local g = validGroups(b.groups)
        if g.error then return response.error(400, g.error) end
        groups = g.groups
    end
    local willBeAdmin = u.isAdmin
    if b.isAdmin ~= nil then willBeAdmin = b.isAdmin end   -- (not "x and y or z": wrong when y is false)
    local adminProblem = adminGroupProblem(willBeAdmin, groups)
    if adminProblem then
        return response.error(400, adminProblem .. (demoting and ('. Remove "' .. name .. '" from them first.') or ""))
    end
    local defaultGroup = u.defaultGroup
    if b.defaultGroup ~= nil then
        local wanted = (b.defaultGroup == cjson.null or b.defaultGroup == "") and nil or tostring(b.defaultGroup):lower()
        if wanted and not contains(groups, wanted) then return response.error(400, "defaultGroup must be one of the user's groups") end
        defaultGroup = wanted
    end

    -- All checks passed: apply (in one transaction)
    local newDefault = fixDefault(groups, defaultGroup)
    local isAdmin = u.isAdmin
    if b.isAdmin ~= nil and b.isAdmin ~= u.isAdmin then
        isAdmin = b.isAdmin
        changes[#changes + 1] = b.isAdmin and "made administrator" or "administrator rights removed"
    end
    local disabled = u.disabled
    if b.disabled ~= nil and b.disabled ~= u.disabled then
        disabled = b.disabled
        changes[#changes + 1] = b.disabled and "disabled" or "enabled"
    end
    if b.groups ~= nil then table.insert(changes, 1, "groups [" .. table.concat(groups, ",") .. "]") end
    if b.defaultGroup ~= nil then changes[#changes + 1] = "default group " .. (newDefault or "none") end
    local hash = u.passwordHash
    if b.password ~= nil then
        hash = crypto.hashPassword(b.password)
        changes[#changes + 1] = "password changed"
    end
    mustTransaction(function(q)
        if b.groups ~= nil then writeGroups(q, name, groups) end
        local r, e = q("UPDATE users SET password_hash = $2, is_admin = $3, disabled = $4, default_group = $5 WHERE username = $1",
            name, hash, isAdmin, disabled, newDefault)
        if not r then error(e, 0) end
        return true
    end)

    -- End their logins when access is taken away or the password is reset by someone else
    if disabled or (b.password ~= nil and not self) then sessions.destroyUser(name) end
    -- A new password or enabling the account also lifts a login lock (step 10a)
    if b.password ~= nil or b.disabled == false then loginlimit.clear(name) end
    audit('updated user "' .. name .. '": ' .. (#changes > 0 and table.concat(changes, ", ") or "no change"))
    return response.success({ user = users.publicUser(users.getUser(name)) })
end

function M.deleteUser(path)
    local name = nameFrom(USERS_PREFIX)
    local u = users.getUser(name)
    if not u then return response.error(404, 'No user named "' .. name .. '"') end
    if name == ngx.ctx.user.username then
        return response.error(400, "You cannot delete your own account. Ask another administrator.")
    end
    if users.wouldRemoveLastAdmin(u) then
        return response.error(409, '"' .. name .. '" is the last active administrator and cannot be deleted')
    end
    local dropped = tonumber(db.mustQueryOne("SELECT count(*) AS n FROM group_requests WHERE username = $1", name).n) or 0
    -- logins and join requests go with the user (ON DELETE CASCADE); tiddlers keep the owner name
    db.mustQuery("DELETE FROM users WHERE username = $1", name)
    audit('deleted user "' .. name .. '"' .. (dropped > 0 and (" (and " .. dropped .. " join request(s))") or ""))
    return response.success({ deleted = name })
end

-- ------------------------------------------------------------------ groups

local GROUP_SQL = [[
SELECT g.name, g.description, g.visibility, ]] .. users.ISO:format("g.created") .. [[ AS created,
       (SELECT count(*) FROM user_groups ug WHERE ug.group_name = g.name) AS users,
       (SELECT count(*) FROM tiddler_groups tg WHERE tg.group_name = g.name) AS tiddlers,
       (SELECT count(*) FROM group_requests r WHERE r.group_name = g.name AND r.status = 'pending') AS pending
FROM groups g
]]

-- A group as sent to the admin panel
local function groupInfo(row)
    return {
        name = row.name,
        description = row.description or "",
        visibility = users.groupVisibility(row),
        created = row.created or cjson.null,
        users = tonumber(row.users) or 0,
        tiddlers = tonumber(row.tiddlers) or 0,
        pendingRequests = tonumber(row.pending) or 0,
    }
end

local function getGroup(name)
    return db.mustQueryOne(GROUP_SQL .. " WHERE g.name = $1", name)
end

function M.listGroups(path)
    local list = response.array({})
    for _, row in ipairs(db.mustQuery(GROUP_SQL .. " ORDER BY g.name")) do
        list[#list + 1] = groupInfo(row)
    end
    return response.success(list)
end

function M.createGroup(path)
    local b = bodyObject()
    if not b then return true end
    local name = users.normalizeName(b.name)
    local problem = users.checkGroupName(name)
    if problem then return response.error(400, problem) end
    local description = type(b.description) == "string" and users.cutText(users.trim(b.description), 500) or ""
    local visibility = b.visibility == nil and "private" or b.visibility
    local vProblem = users.checkVisibility(visibility)
    if vProblem then return response.error(400, vProblem) end
    if getGroup(name) then return response.error(409, 'A group named "' .. name .. '" already exists') end
    db.mustQuery("INSERT INTO groups (name, description, visibility) VALUES ($1, $2, $3)", name, description, visibility)
    audit('created group "' .. name .. '" (' .. visibility .. ")")
    return response.success({ group = groupInfo(getGroup(name)) })
end

function M.updateGroup(path)
    local name = nameFrom(GROUPS_PREFIX)
    local row = getGroup(name)
    if not row then return response.error(404, 'No group named "' .. name .. '"') end
    local b = bodyObject()
    if not b then return true end
    if b.description == nil and b.visibility == nil then
        return response.error(400, "Give description and/or visibility")
    end
    if b.description ~= nil and type(b.description) ~= "string" then return response.error(400, "description must be text") end
    local before = users.groupVisibility(row)
    local visibility = b.visibility == nil and before or b.visibility
    local vProblem = users.checkVisibility(visibility)
    if vProblem then return response.error(400, vProblem) end

    -- Administrators-only: refused while normal users are members
    if visibility == "admin" and before ~= "admin" then
        local normal = {}
        for _, r in ipairs(db.mustQuery([[SELECT ug.username FROM user_groups ug JOIN users u ON u.username = ug.username
                WHERE ug.group_name = $1 AND NOT u.is_admin ORDER BY ug.username]], name)) do
            normal[#normal + 1] = r.username
        end
        if #normal > 0 then
            return response.error(409, 'Group "' .. name .. '" has members who are not administrators (' ..
                table.concat(normal, ", ") .. "). Remove them from the group first.")
        end
    end

    local changes = {}
    local description = row.description
    if b.description ~= nil then
        description = users.cutText(users.trim(b.description), 500)
        changes[#changes + 1] = "description"
    end
    if visibility ~= before then changes[#changes + 1] = "visibility " .. before .. " -> " .. visibility end
    local closed = 0
    mustTransaction(function(q)
        local r, e = q("UPDATE groups SET description = $2, visibility = $3 WHERE name = $1", name, description, visibility)
        if not r then error(e, 0) end
        if before == "public" and visibility ~= "public" then
            -- the group is no longer open for requests: close the waiting ones
            r, e = q([[UPDATE group_requests SET status = 'rejected', decided = now(), decided_by = $2, reason = $3
                WHERE group_name = $1 AND status = 'pending']], name, ngx.ctx.user.username, "The group is no longer open for requests")
            if not r then error(e, 0) end
            closed = r.affected_rows or 0
        end
        return true
    end)
    if closed > 0 then changes[#changes + 1] = closed .. " open join request(s) closed" end
    audit('updated group "' .. name .. '": ' .. (#changes > 0 and table.concat(changes, ", ") or "no change"))
    return response.success({ group = groupInfo(getGroup(name)), closedRequests = closed })
end

function M.deleteGroup(path)
    local name = nameFrom(GROUPS_PREFIX)
    local row = getGroup(name)
    if not row then return response.error(404, 'No group named "' .. name .. '"') end
    local info = groupInfo(row)
    local force = request.query("force") == "true"
    if (info.users > 0 or info.tiddlers > 0) and not force then
        return response.error(409, 'Group "' .. name .. '" is used by ' .. info.users .. " user(s) and " ..
            info.tiddlers .. " tiddler(s). Delete with force to remove it from all of them.")
    end
    local droppedRequests = tonumber(db.mustQueryOne("SELECT count(*) AS n FROM group_requests WHERE group_name = $1", name).n) or 0
    mustTransaction(function(q)
        -- Users whose default group this was get their first remaining group as default
        local affected, e = q([[SELECT username FROM users WHERE default_group = $1]], name)
        if not affected then error(e, 0) end
        -- Memberships, tiddler groups and join requests go with the group (ON DELETE CASCADE);
        -- a tiddler left with no group becomes admin-only
        local r
        r, e = q("DELETE FROM groups WHERE name = $1", name)
        if not r then error(e, 0) end
        for _, a in ipairs(affected) do
            r, e = q([[UPDATE users SET default_group = (SELECT group_name FROM user_groups
                WHERE user_groups.username = users.username ORDER BY position, group_name LIMIT 1) WHERE username = $1]], a.username)
            if not r then error(e, 0) end
        end
        return true
    end)
    audit('deleted group "' .. name .. '" (removed from ' .. info.users .. " user(s), " .. info.tiddlers .. " tiddler(s)" ..
        (droppedRequests > 0 and (", " .. droppedRequests .. " join request(s)") or "") .. ")")
    return response.success({ deleted = name, removedFromUsers = info.users, removedFromTiddlers = info.tiddlers })
end

-- ------------------------------------------------------------------ tiddler groups / owner

function M.listTiddlers(path)
    local onlyUngrouped = request.query("ungrouped") == "true"
    local list = response.array({})
    for _, t in ipairs(storage.listAll(false)) do
        if not onlyUngrouped or #acl.tiddlerGroups(t) == 0 then
            list[#list + 1] = {
                title = t.title,
                groups = response.array(acl.tiddlerGroups(t)),
                owner = t.owner or cjson.null,
                modified = t.modified,
                modifier = t.modifier,
                tags = t.tags,
            }
        end
    end
    return response.success(list)
end

local function titlesFrom(b)
    if not request.isArray(b.titles) or #b.titles == 0 or not allStrings(b.titles) then
        return nil
    end
    return b.titles
end

function M.setTiddlerGroups(path)
    local b = bodyObject()
    if not b then return true end
    local titles = titlesFrom(b)
    if not titles then return response.error(400, "titles must be a non-empty list of tiddler titles") end
    local mode = b.mode or "set"
    if mode ~= "set" and mode ~= "add" and mode ~= "remove" then
        return response.error(400, 'mode must be "set", "add" or "remove"')
    end
    local g = validGroups(b.groups)
    if g.error then return response.error(400, g.error) end
    if mode ~= "set" and #g.groups == 0 then return response.error(400, "give at least one group to " .. mode) end

    local updated, notFound = response.array({}), response.array({})
    for _, title in ipairs(titles) do
        local t = storage.get(title)
        if not t then
            notFound[#notFound + 1] = title
        else
            local groups = {}
            if mode == "set" then
                for _, x in ipairs(g.groups) do groups[#groups + 1] = x end
            elseif mode == "add" then
                for _, x in ipairs(acl.tiddlerGroups(t)) do groups[#groups + 1] = x end
                for _, x in ipairs(g.groups) do
                    if not contains(groups, x) then groups[#groups + 1] = x end
                end
            else
                for _, x in ipairs(acl.tiddlerGroups(t)) do
                    if not contains(g.groups, x) then groups[#groups + 1] = x end
                end
            end
            storage.setGroups(title, groups)
            updated[#updated + 1] = { title = title, groups = response.array(groups) }
        end
    end
    audit(mode .. " groups [" .. table.concat(g.groups, ",") .. "] on " .. #updated .. " tiddler(s)" ..
        (#notFound > 0 and (", " .. #notFound .. " not found") or ""))
    return response.success({ updated = updated, notFound = notFound })
end

-- Give tiddlers an owner (e.g. older tiddlers that have none), or remove the owner
function M.setTiddlerOwner(path)
    local b = bodyObject()
    if not b then return true end
    local titles = titlesFrom(b)
    if not titles then return response.error(400, "titles must be a non-empty list of tiddler titles") end
    local owner = nil
    if b.owner ~= nil and b.owner ~= cjson.null and b.owner ~= "" then
        owner = users.normalizeName(b.owner)
        if not users.getUser(owner) then return response.error(400, 'No user named "' .. owner .. '"') end
    end
    local updated, notFound = response.array({}), response.array({})
    for _, title in ipairs(titles) do
        if not storage.get(title) then
            notFound[#notFound + 1] = title
        else
            storage.setOwner(title, owner)
            updated[#updated + 1] = { title = title, owner = owner or cjson.null }
        end
    end
    audit("owner " .. (owner or "(none)") .. " set on " .. #updated .. " tiddler(s)" ..
        (#notFound > 0 and (", " .. #notFound .. " not found") or ""))
    return response.success({ updated = updated, notFound = notFound })
end

-- ------------------------------------------------------------------ join requests

function M.listRequests(path)
    return response.success(requests.list(request.query("status") == "pending"))
end

function M.decideRequest(path)
    local id = request.titleFromUri(REQUESTS_PREFIX) or ""
    local b = bodyObject()
    if not b then return true end
    if b.action ~= "approve" and b.action ~= "reject" then
        return response.error(400, 'action must be "approve" or "reject"')
    end
    local reason = requests.cleanText(b.reason, "reason")
    if reason.error then return response.error(400, reason.error) end

    local r = requests.get(id)
    if not r then return response.error(404, "No such request") end
    if r.status ~= "pending" then return response.error(409, "This request was already " .. r.status) end

    local status = b.action == "approve" and "approved" or "rejected"
    if b.action == "approve" then
        local u = users.getUser(r.username)
        if not u then return response.error(409, 'User "' .. r.username .. '" no longer exists. Reject the request instead.') end
        if not getGroup(r.group_name) then
            return response.error(409, 'Group "' .. r.group_name .. '" no longer exists. Reject the request instead.')
        end
        local problem = adminGroupProblem(u.isAdmin, { r.group_name })
        if problem then return response.error(409, problem) end
    end
    mustTransaction(function(q)
        if b.action == "approve" then
            -- the group is added at the end of the user's groups; a user without a default gets it
            local x, e = q([[INSERT INTO user_groups (username, group_name, position)
                SELECT $1, $2, COALESCE(max(position) + 1, 0) FROM user_groups WHERE username = $1
                ON CONFLICT DO NOTHING]], r.username, r.group_name)
            if not x then error(e, 0) end
            x, e = q([[UPDATE users SET default_group = (SELECT group_name FROM user_groups
                WHERE user_groups.username = users.username ORDER BY position, group_name LIMIT 1)
                WHERE username = $1 AND default_group IS NULL]], r.username)
            if not x then error(e, 0) end
        end
        local x, e = q([[UPDATE group_requests SET status = $2, decided = now(), decided_by = $3, reason = $4
            WHERE id = $1 AND status = 'pending']], id, status, ngx.ctx.user.username, reason.text)
        if not x then error(e, 0) end
        return true
    end)
    audit(status .. ' the request of "' .. r.username .. '" to join "' .. r.group_name .. '"' ..
        (reason.text ~= "" and (" (" .. reason.text .. ")") or ""))
    return response.success({ request = requests.publicRequest(requests.get(id)) })
end

return M
