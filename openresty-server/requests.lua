-- requests - requests to join a group, in the group_requests table
-- Node counterpart: access-server/lib/requests.js (requests.json)
--
--   status: "pending" | "approved" | "rejected" | "cancelled"
-- A user asks to join a PUBLIC group (handlers/groups.lua, step 12e); an administrator
-- approves (the group is added to the user) or rejects (handlers/admin.lua). Handled
-- requests are kept as history for the admin panel. Requests of a deleted user or group
-- are removed with it (the database does that: ON DELETE CASCADE).

local cjson = require("cjson")
local str = require("resty.string")
local rand = require("resty.openssl.rand")
local db = require("db")
local response = require("response")
local users = require("users")

local M = {}

M.MAX_MESSAGE = 500            -- characters in a request message or a rejection reason
M.MAX_PENDING_PER_USER = 20

function M.newId()
    return str.to_hex(assert(rand.bytes(8)))
end

-- Clean an optional text from a request (message or reason). Returns { text } or { error }
function M.cleanText(value, what)
    if value == nil or value == cjson.null then return { text = "" } end
    if type(value) ~= "string" then return { error = what .. " must be text" } end
    local text = users.trim(value)
    if users.charCount(text) > M.MAX_MESSAGE then
        return { error = what .. " is too long (at most " .. M.MAX_MESSAGE .. " characters)" }
    end
    return { text = text }
end

M.SELECT = [[
SELECT r.id, r.username, r.group_name, r.message, r.status, r.reason, r.decided_by,
       ]] .. users.ISO:format("r.created") .. [[ AS created,
       ]] .. users.ISO:format("r.decided") .. [[ AS decided
FROM group_requests r
]]

-- What a request looks like in replies (the same fields, always all present)
function M.publicRequest(row)
    return {
        id = row.id,
        username = row.username,
        group = row.group_name,
        message = row.message or "",
        status = row.status,
        created = row.created or cjson.null,
        decided = row.decided or cjson.null,
        decidedBy = row.decided_by or cjson.null,
        reason = row.reason or "",
    }
end

function M.get(id)
    return db.mustQueryOne(M.SELECT .. " WHERE r.id = $1", id)
end

-- The waiting request of this user for this group, or nil
function M.pendingFor(username, group)
    return db.mustQueryOne(M.SELECT .. " WHERE r.username = $1 AND r.group_name = $2 AND r.status = 'pending'", username, group)
end

-- name -> waiting request, for every group this user waits for
function M.pendingByGroup(username)
    local map = {}
    for _, row in ipairs(db.mustQuery(M.SELECT .. " WHERE r.username = $1 AND r.status = 'pending'", username)) do
        map[row.group_name] = row
    end
    return map
end

function M.pendingCount(username)
    return tonumber(db.mustQueryOne("SELECT count(*) AS n FROM group_requests WHERE username = $1 AND status = 'pending'", username).n) or 0
end

-- All requests, newest first (onlyPending: only the waiting ones)
function M.list(onlyPending)
    local list = response.array({})
    local where = onlyPending and " WHERE r.status = 'pending'" or ""
    for _, row in ipairs(db.mustQuery(M.SELECT .. where .. " ORDER BY r.created DESC, r.id")) do
        list[#list + 1] = M.publicRequest(row)
    end
    return list
end

return M
