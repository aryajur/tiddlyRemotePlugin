-- db - the one place that talks to PostgreSQL (pgmoon) while serving requests
-- Settings: DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD (from .env via settings.lua)
--
--     local db = require("db")
--     local rows, err = db.query("SELECT * FROM users WHERE username = $1", name)
--     local one, err  = db.queryOne("SELECT count(*) AS n FROM users")
--     local rows      = db.mustQuery(...)                   -- handlers: a failure -> JSON 500
--     local ok, err   = db.transaction(function(q)          -- q = query on the SAME connection
--         q("INSERT INTO groups (name) VALUES ($1)", "hr")
--         q("UPDATE ...")
--         return true                                       -- anything else / an error -> ROLLBACK
--     end)
--
-- RULES
--   * Values are NEVER pasted into SQL text: always $1, $2 ... with arguments (pgmoon
--     sends them separately, so a title like  x'; DROP TABLE users --  is just text).
--   * No PostgreSQL ARRAY columns in results: pgmoon needs the C library lpeg to read
--     them. Lists are stored/returned as JSON (jsonb, json_agg) - pgmoon decodes those.
--   * Every query returns  rows  or  nil, error  (house convention); nothing throws,
--     so a request handler decides what the user sees (usually a JSON 500).
--   * Connections go back to a pool after every call (setkeepalive), and are closed on
--     errors, so a broken connection is never reused.
-- Migrations (models/postgresql) use their own connection code (house migrations.lua).

local pgmoon = require("pgmoon")
local settings = require("settings")
local env = require("env_helper")
local log = require("log_helper")

local M = {}

-- log prefix; also works outside a request (tools run with "resty"), where the house
-- log_helper cannot read ngx.var
local function context()
    local ok, c = pcall(log.build_context)
    return ok and c or ""
end

local POOL_SIZE = 10           -- connections kept open per nginx worker
local IDLE_TIMEOUT = 60000     -- ms an unused connection stays in the pool
local TIMEOUT = 10000          -- ms for connect and for each query

local function config()
    return {
        host = settings.get("DB_HOST"),
        port = settings.get("DB_PORT"),
        database = settings.get("DB_NAME"),
        user = settings.get("DB_USER"),
        password = env.get("DB_PASSWORD"),
        pool = "tiddly:" .. settings.get("DB_USER") .. "@" .. settings.get("DB_HOST") .. ":" ..
            settings.get("DB_PORT") .. "/" .. settings.get("DB_NAME"),
    }
end

local function connect()
    local cfg = config()
    if not cfg.password then
        return nil, "DB_PASSWORD is not set"
    end
    local pg = pgmoon.new(cfg)
    pg:settimeout(TIMEOUT)
    local ok, err = pg:connect()
    if not ok then
        return nil, "cannot connect to the database: " .. tostring(err)
    end
    return pg
end

local function release(pg, healthy)
    if healthy then
        pg:keepalive(IDLE_TIMEOUT, POOL_SIZE)
    else
        pg:disconnect()
    end
end

local function run(pg, sql, ...)
    local rows, err, partial, num_queries = pg:query(sql, ...)
    if not rows then
        return nil, tostring(err)
    end
    return rows
end

-- One query on a pooled connection. rows (a list; for INSERT/UPDATE {affected_rows=n})
function M.query(sql, ...)
    local pg, err = connect()
    if not pg then
        ngx.log(ngx.ERR, context(), "DB ", err)
        return nil, err
    end
    local rows, qerr = run(pg, sql, ...)
    if not rows then
        ngx.log(ngx.ERR, context(), "DB query failed: ", qerr)
    end
    -- A failed query is a normal SQL error (the connection is fine); a timeout is not
    release(pg, rows ~= nil or not tostring(qerr):find("timeout"))
    return rows, qerr
end

-- The first row, or nil (no row) / nil, error
function M.queryOne(sql, ...)
    local rows, err = M.query(sql, ...)
    if not rows then return nil, err end
    return rows[1]
end

-- fn(q) runs inside BEGIN ... COMMIT on one connection. q(sql, ...) returns rows or
-- nil, error. COMMIT only if fn returns true; an error, nil/false, or a failed COMMIT
-- -> ROLLBACK. Returns  true  or  nil, error  (plus fn's second return value).
function M.transaction(fn)
    local pg, err = connect()
    if not pg then
        ngx.log(ngx.ERR, context(), "DB ", err)
        return nil, err
    end
    local okBegin, berr = run(pg, "BEGIN")
    if not okBegin then
        release(pg, false)
        return nil, berr
    end
    local q = function(sql, ...) return run(pg, sql, ...) end
    local stat, result, extra = pcall(fn, q)
    if stat and result == true then
        local okCommit, cerr = run(pg, "COMMIT")
        if okCommit then
            release(pg, true)
            return true, extra
        end
        run(pg, "ROLLBACK")
        release(pg, false)
        return nil, cerr
    end
    run(pg, "ROLLBACK")
    release(pg, true)
    if not stat then
        ngx.log(ngx.ERR, context(), "DB transaction error: ", tostring(result))
        return nil, tostring(result)
    end
    return nil, extra or "transaction cancelled"
end

-- For request handlers: like query/queryOne, but a database failure raises an error.
-- root.lua catches it, logs it and answers a JSON 500 "Internal server error", so a
-- broken database never produces a half-done or misleading reply.
function M.mustQuery(sql, ...)
    local rows, err = M.query(sql, ...)
    if not rows then error("database: " .. tostring(err), 0) end
    return rows
end

function M.mustQueryOne(sql, ...)
    return M.mustQuery(sql, ...)[1]
end

-- Is the database reachable and migrated? -> "ok" | "no tables" | "unreachable"
function M.status()
    local row, err = M.queryOne("SELECT to_regclass('public.users') IS NOT NULL AS migrated")
    if not row then
        return err and err:find("cannot connect") and "unreachable" or "error"
    end
    return row.migrated and "ok" or "no tables"
end

return M
