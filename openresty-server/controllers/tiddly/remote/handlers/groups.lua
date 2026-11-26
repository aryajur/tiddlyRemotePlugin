-- Company groups and join requests for the logged-in user
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/groups.js
--
--   GET    /api/me/groups               -> DATA: {
--                                            username, isAdmin, myGroups,
--                                            groups: [ {name, description, visibility, member,
--                                                       pending: {id, message, created} | null,
--                                                       canRequest} ],
--                                            pendingCount }
--          A normal user gets every PUBLIC group plus the private groups they are in
--          (administrators-only groups never). An administrator gets every group.
--   POST   /api/me/group-requests {group, message?}  -> ask to join a public group
--                                                       DATA: { request }
--   DELETE /api/me/group-requests/<id>               -> withdraw my waiting request
--                                                       DATA: { request }
--
-- Only administrators approve or reject (handlers/admin.lua, the admin panel).
-- A group that is not public answers exactly like a missing one (404), so private and
-- administrators-only group names cannot be discovered.

local cjson = require("cjson")
local log = require("log_helper")
local request = require("request")
local response = require("response")
local db = require("db")
local users = require("users")
local acl = require("acl")
local requests = require("requests")

local M = {}

local REQUESTS_PREFIX = "/api/me/group-requests/"
local NO_SUCH_GROUP = "No such group"

function M.list(path)
    local user = ngx.ctx.user
    local waiting = requests.pendingByGroup(user.username)
    local result = response.array({})
    for _, g in ipairs(db.mustQuery("SELECT name, description, visibility FROM groups ORDER BY name")) do
        local visibility = users.groupVisibility(g)
        local member = acl.isMember(user, g.name)
        if user.isAdmin or visibility == "public" or member then
            local pending = waiting[g.name]
            result[#result + 1] = {
                name = g.name,
                description = g.description or "",
                visibility = visibility,
                member = member,
                pending = pending and { id = pending.id, message = pending.message or "", created = pending.created } or cjson.null,
                canRequest = not user.isAdmin and visibility == "public" and not member and not pending,
            }
        end
    end
    return response.success({
        username = user.username,
        isAdmin = user.isAdmin,
        myGroups = response.array(user.groups),
        groups = result,
        pendingCount = requests.pendingCount(user.username),
    })
end

function M.create(path)
    local user = ngx.ctx.user
    local body = request.jsonBody()
    if body.error then return response.error(400, body.error) end
    local b = body.data
    if type(b) ~= "table" or request.isArray(b) then return response.error(400, "Request body must be a JSON object") end
    if user.isAdmin then return response.error(400, "Administrators can already access every group") end

    local group = type(b.group) == "string" and users.normalizeName(b.group) or ""
    if group == "" then return response.error(400, "group is required") end
    if acl.isMember(user, group) then return response.error(409, 'You are already a member of "' .. group .. '"') end
    local def = db.mustQueryOne("SELECT visibility FROM groups WHERE name = $1", group)
    if not def or users.groupVisibility(def) ~= "public" then return response.error(404, NO_SUCH_GROUP) end

    local message = requests.cleanText(b.message, "message")
    if message.error then return response.error(400, message.error) end

    if requests.pendingFor(user.username, group) then
        return response.error(409, 'You already asked to join "' .. group .. '". An administrator will decide.')
    end
    if requests.pendingCount(user.username) >= requests.MAX_PENDING_PER_USER then
        return response.error(429, "Too many open requests. Wait for an administrator to handle them.")
    end
    local id = requests.newId()
    -- The unique index allows only one waiting request per user and group: a second one
    -- sent at the same moment fails here instead of being stored twice
    local ok, err = db.query("INSERT INTO group_requests (id, username, group_name, message) VALUES ($1, $2, $3, $4)",
        id, user.username, group, message.text)
    if not ok then
        if tostring(err):find("group_requests_one_pending", 1, true) then
            return response.error(409, 'You already asked to join "' .. group .. '". An administrator will decide.')
        end
        error("database: " .. tostring(err), 0)
    end
    ngx.log(ngx.NOTICE, log.build_context(), "GROUP REQUEST ", user.username, ': asks to join "', group, '"')
    return response.success({ request = requests.publicRequest(requests.get(id)) })
end

function M.cancel(path)
    local user = ngx.ctx.user
    local id = request.titleFromUri(REQUESTS_PREFIX) or ""
    local r = requests.get(id)
    -- Someone else's request answers like a missing one
    if not r or r.username ~= user.username then return response.error(404, "No such request") end
    if r.status ~= "pending" then return response.error(409, "This request was already " .. r.status) end
    db.mustQuery([[UPDATE group_requests SET status = 'cancelled', decided = now(), decided_by = $2
        WHERE id = $1 AND status = 'pending']], id, user.username)
    ngx.log(ngx.NOTICE, log.build_context(), "GROUP REQUEST ", user.username, ': withdrew the request to join "', r.group_name, '"')
    return response.success({ request = requests.publicRequest(requests.get(id)) })
end

return M
