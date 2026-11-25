-- GET /health - is the server alive? (no login needed)
-- Node counterpart: access-server/controllers/tiddly/remote/handlers/health.js
--
--   status          "ok" (the server answers)
--   authMode        "users"
--   storage         "postgresql" - tells the step 09 tests that tiddlers are not files
--   database        "ok" | "no tables" (migrations not run) | "unreachable" | "error"
--   setupRequired   true while no user exists yet (the admin panel then shows its
--                   "create the first administrator" screen); false otherwise
--   ungroupedPolicy who sees tiddlers without a group ("admin" / "everyone")
-- The Node server's dataDir has no counterpart here (the data is in PostgreSQL).

local response = require("response")
local settings = require("settings")
local db = require("db")

local M = {}

function M.handle(path)
    local database = db.status()
    local setupRequired = false
    if database == "ok" then
        local row = db.queryOne("SELECT NOT EXISTS (SELECT 1 FROM users) AS empty")
        setupRequired = row ~= nil and row.empty == true
    end
    return response.success({
        status = "ok",
        authMode = settings.get("AUTH_MODE"),
        storage = "postgresql",
        database = database,
        setupRequired = setupRequired,
        ungroupedPolicy = settings.get("UNGROUPED_POLICY"),
    })
end

return M
