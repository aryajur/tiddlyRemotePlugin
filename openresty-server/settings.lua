-- settings - the server settings with their defaults, in one place.
-- Values come from the environment (.env, loaded by startNginX.sh) through the house
-- env_helper.lua, which has no defaults of its own; a setting that is not set (or
-- empty) gets the default below.
-- Node counterpart: the DEFAULTS table of access-server/lib/env_helper.js
--
--     local settings = require("settings")
--     settings.get("SESSION_TTL")      -> "28800" unless .env says otherwise

local env = require("env_helper")

local M = {}

M.DEFAULTS = {
    AUTH_MODE = "users",              -- username/password login
    SESSION_TTL = "28800",            -- login valid for 8 hours (seconds)
    SETUP_ALLOW_REMOTE = "false",     -- "true" = first-admin setup also from other computers
    UNGROUPED_POLICY = "admin",       -- tiddlers with no group: "admin" (admins only) or "everyone"
    CORS_ORIGIN = "*",                -- browser origin allowed to call the API
    LOGIN_MAX_FAILURES = "5",         -- wrong passwords for one username before it is locked
    LOGIN_LOCK_SECONDS = "900",       -- how long (and within which time) - 15 minutes
    PUBLIC_SERVER_URL = "",           -- address built into downloaded wikis ("" = the one used to download)
    WIKI_FILE_NAME = "Muhoort-Wiki.html", -- file name of the downloaded wiki (step 14c)
    SUBDOMAIN = "wiki",               -- only used in log lines
    DOMAIN = "localhost",
    DB_HOST = "127.0.0.1",
    DB_PORT = "5432",
    DB_NAME = "tiddlywiki",
    DB_USER = "tiddlywiki",
    -- DB_PASSWORD has no default: startNginX.sh refuses to start without it
}

function M.get(name)
    local value = env.get(name)
    if value == nil or value == "" then
        return M.DEFAULTS[name]
    end
    return value
end

return M
