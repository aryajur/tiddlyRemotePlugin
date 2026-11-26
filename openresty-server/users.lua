-- users - users and groups in PostgreSQL (tables users, user_groups, groups)
-- Node counterpart: access-server/lib/users.js (users.json / groups.json)
--
-- Read on EVERY request (no caching), so a change - by the admin API or by hand in the
-- database - takes effect on the very next request, as on the Node server.
-- Usernames are stored and looked up in lower case ("Alice" and "alice" are the same user).
--
-- Group visibility:
--   public  - every logged-in user sees the group and may ask to join it (an admin approves)
--   private - only its members (and administrators) see it; only an admin adds people
--   admin   - administrators only: only they see it, and only they can be members
--
-- Step 12c: what login and the tiddler API need. The admin parts follow in step 12d.

local cjson = require("cjson")
local db = require("db")
local response = require("response")

local M = {}

M.MIN_PASSWORD = 8
M.MAX_PASSWORD = 1024
M.VISIBILITIES = { public = true, private = true, admin = true }

-- created as the Node server writes it: 2026-11-24T10:15:00.000Z
M.ISO = [[to_char(%s AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')]]

local function charCount(s)
    -- characters, not bytes (Node counts characters too)
    local _, n = s:gsub("[^\128-\191]", "")
    return n
end

function M.normalizeName(name)
    if type(name) ~= "string" then return "" end
    return (name:gsub("^%s+", ""):gsub("%s+$", ""):lower())
end

-- Validation helpers: return an error message, or nil if fine
function M.checkUsername(name)
    if type(name) == "string" and #name >= 3 and #name <= 32 and name:match("^[a-z0-9_%.%-]+$") then
        return nil
    end
    return 'Username must be 3-32 characters: letters, digits, "_", "." or "-"'
end

function M.checkPassword(password)
    if type(password) ~= "string" or charCount(password) < M.MIN_PASSWORD then
        return "Password must be at least " .. M.MIN_PASSWORD .. " characters"
    end
    if charCount(password) > M.MAX_PASSWORD then return "Password is too long" end
    return nil
end

function M.checkGroupName(name)
    if type(name) == "string" and #name >= 2 and #name <= 32 and name:match("^[a-z0-9_%.%-]+$") then
        return nil
    end
    return 'Group name must be 2-32 characters: letters, digits, "_", "." or "-"'
end

function M.groupVisibility(record)
    if record and M.VISIBILITIES[record.visibility] then return record.visibility end
    return "public"
end

local USER_SQL = [[
SELECT u.username, u.password_hash, u.is_admin, u.disabled, u.default_group,
       ]] .. M.ISO:format("u.created") .. [[ AS created,
       COALESCE((SELECT json_agg(ug.group_name ORDER BY ug.position, ug.group_name)
                 FROM user_groups ug WHERE ug.username = u.username), '[]'::json) AS groups
FROM users u
]]

-- A database row -> the user record the rest of the code uses (as in users.json)
local function record(row)
    if not row then return nil end
    return {
        username = row.username,
        passwordHash = row.password_hash,
        isAdmin = row.is_admin == true,
        disabled = row.disabled == true,
        defaultGroup = row.default_group,      -- nil when NULL
        created = row.created,
        groups = response.array(row.groups or {}),
    }
end

-- The stored user (with passwordHash) or nil
function M.getUser(username)
    return record(db.mustQueryOne(USER_SQL .. " WHERE u.username = $1", M.normalizeName(username)))
end

function M.userCount()
    return tonumber(db.mustQueryOne("SELECT count(*) AS n FROM users").n) or 0
end

-- What may be sent to a browser: never the password hash.
-- cjson.null makes a missing value JSON null (as the Node server sends it).
function M.publicUser(user)
    return {
        username = user.username,
        groups = response.array(user.groups or {}),
        defaultGroup = user.defaultGroup or cjson.null,
        isAdmin = user.isAdmin == true,
        disabled = user.disabled == true,
        created = user.created or cjson.null,
    }
end

-- name -> { visibility = ... } for every group (read once per request by the caller)
function M.groupDefs()
    local defs = {}
    for _, row in ipairs(db.mustQuery("SELECT name, visibility FROM groups")) do
        defs[row.name] = { visibility = row.visibility }
    end
    return defs
end

-- Names in the list that are not existing groups ({} if all exist)
function M.unknownGroups(list)
    local unknown = {}
    if not list or #list == 0 then return unknown end
    local rows = db.mustQuery([[SELECT g FROM jsonb_array_elements_text($1::jsonb) AS g
        WHERE g NOT IN (SELECT name FROM groups)]], cjson.encode(response.array(list)))
    for _, row in ipairs(rows) do unknown[#unknown + 1] = row.g end
    return unknown
end

return M
