-- db_check - checks the database after the migrations: tables, rules (keys, cascades,
-- unique waiting request), JSON lists, unusual titles, and db.lua (query, errors,
-- transactions). Everything is done inside a transaction that is ROLLED BACK, so
-- the database is exactly as before afterwards (one tiny commit test is removed again).
--
-- Run in WSL, inside the openresty-server folder, after models/postgresql/migrate.sh:
--     tools/run.sh tools/db_check.lua
-- Expected last line: ALL <n> CHECKS PASSED

local db = require("db")
local response = require("response")      -- also sets the cjson list handling
local cjson = require("cjson")

local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print("PASS " .. name)
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
    end
end

print("Database: " .. (os.getenv("DB_USER") or "?") .. "@" .. (os.getenv("DB_HOST") or "?") .. "/" .. (os.getenv("DB_NAME") or "?") .. "\n")

-- ---- reachable and migrated ----
local status = db.status()
check("database reachable and migrated (db.status() = ok)", status == "ok", status)
if status ~= "ok" then
    print("\nRun models/postgresql/migrate.sh first (and check DB_* in .env).")
    os.exit(1)
end

local rows = db.query([[SELECT table_name FROM information_schema.tables
    WHERE table_schema = 'public' ORDER BY table_name]])
local names = {}
for _, r in ipairs(rows or {}) do names[#names + 1] = r.table_name end
local list = table.concat(names, ",")
check("all tables exist", list == "_migrations,audit_log,group_requests,groups,sessions,tiddler_groups,tiddlers,user_groups,users", list)

local last = db.queryOne("SELECT last_key FROM _migrations WHERE id = 1")
check("_MIGRATIONS records the last migration (202611241040)", last and last.last_key == "202611241040", last and last.last_key)

-- ---- db.query error handling ----
local bad, err = db.query("SELECT * FROM no_such_table")
check("a failing query returns nil + message (does not throw)", bad == nil and type(err) == "string" and err:find("no_such_table") ~= nil, err)

-- ---- rules, inside a transaction that is rolled back ----
local TRICKY = "zz_chk'; DROP TABLE users; -- äöü €"
local ok, terr = db.transaction(function(q)
    -- savepoint helper: run a statement that is EXPECTED to fail, then continue
    local function fails(sql, ...)
        q("SAVEPOINT s")
        local r, e = q(sql, ...)
        q("ROLLBACK TO SAVEPOINT s")
        return r == nil, e
    end

    q("INSERT INTO groups (name, description, visibility) VALUES ($1, $2, $3)", "zz-chk", "check group", "public")
    q("INSERT INTO groups (name) VALUES ($1)", "zz-chk2")
    local g = q("SELECT visibility FROM groups WHERE name = $1", "zz-chk2")
    check("a new group without visibility is private", g and g[1].visibility == "private", g and g[1] and g[1].visibility)
    check("unknown visibility is refused", fails("INSERT INTO groups (name, visibility) VALUES ('zz-chk3', 'secret')"))
    check("group names must be lower case", fails("INSERT INTO groups (name) VALUES ('ZZ-Big')"))

    q("INSERT INTO users (username, password_hash, default_group) VALUES ($1, $2, $3)", "zz_chk", "pbkdf2$1$00$00", "zz-chk")
    check("usernames must be lower case", fails("INSERT INTO users (username, password_hash) VALUES ('ZZ_Big', 'x')"))
    check("a user cannot have a default group that does not exist", fails("INSERT INTO users (username, password_hash, default_group) VALUES ('zz_chk9', 'x', 'zz-none')"))
    q("INSERT INTO user_groups (username, group_name, position) VALUES ($1, $2, 1), ($1, $3, 0)", "zz_chk", "zz-chk", "zz-chk2")
    local ug = q("SELECT COALESCE(json_agg(group_name ORDER BY position), '[]'::json) AS groups FROM user_groups WHERE username = $1", "zz_chk")
    check("group order is kept (position)", ug and table.concat(ug[1].groups, ",") == "zz-chk2,zz-chk", ug and cjson.encode(ug[1].groups))

    -- tiddler with an unusual title, empty tags, fields
    q([[INSERT INTO tiddlers (title, text, tags, fields, modified, modifier, owner)
        VALUES ($1, $2, $3::jsonb, $4::jsonb, $5, $6, $7)]],
        TRICKY, "text with 'quotes' and \"double\"", cjson.encode(response.array({})),
        cjson.encode({ ["remote.storage"] = "true" }), "20261124101500000", "tester", "zz_chk")
    local t = q("SELECT title, text, tags, fields, revision FROM tiddlers WHERE title = $1", TRICKY)
    check("a title with quotes, SQL and non-English letters is stored as plain text", t and t[1] and t[1].title == TRICKY)
    check("users table still exists (no SQL injection)", q("SELECT 1 FROM users LIMIT 1") ~= nil)
    check("empty tags come back as [] (not {})", t and cjson.encode(t[1].tags) == "[]", t and cjson.encode(t[1].tags))
    check("fields come back as an object", t and t[1].fields["remote.storage"] == "true")
    check("text kept exactly, revision starts at 1", t and t[1].text == "text with 'quotes' and \"double\"" and t[1].revision == 1)
    q("INSERT INTO tiddler_groups (title, group_name) VALUES ($1, $2)", TRICKY, "zz-chk")
    check("a tiddler cannot get a group that does not exist", fails("INSERT INTO tiddler_groups (title, group_name) VALUES ($1, 'zz-none')", TRICKY))

    -- join requests: only one waiting request per user and group
    q("INSERT INTO group_requests (id, username, group_name, message) VALUES ('zzr1', 'zz_chk', 'zz-chk2', 'please')")
    check("a second WAITING request for the same group is refused", fails("INSERT INTO group_requests (id, username, group_name) VALUES ('zzr2', 'zz_chk', 'zz-chk2')"))
    q("UPDATE group_requests SET status = 'rejected', decided = now(), reason = 'no' WHERE id = 'zzr1'")
    check("...after a decision the user may ask again", q("INSERT INTO group_requests (id, username, group_name) VALUES ('zzr3', 'zz_chk', 'zz-chk2')") ~= nil)
    check("unknown request status is refused", fails("UPDATE group_requests SET status = 'maybe' WHERE id = 'zzr3'"))

    -- deleting a group: memberships and tiddler groups go, default group becomes empty
    q("INSERT INTO sessions (token_hash, username, expires_at) VALUES ('zzhash', 'zz_chk', now() + interval '1 hour')")
    q("DELETE FROM groups WHERE name = 'zz-chk'")
    local u = q("SELECT default_group FROM users WHERE username = 'zz_chk'")
    check("deleting a group clears it as default group", u and u[1] and u[1].default_group == nil, u and u[1] and tostring(u[1].default_group))
    local tg = q("SELECT count(*) AS n FROM tiddler_groups WHERE title = $1", TRICKY)
    check("deleting a group removes it from tiddlers", tg and tg[1].n == 0, tg and tg[1].n)

    -- deleting a user: sessions and requests go, the tiddler keeps its owner name
    q("DELETE FROM users WHERE username = 'zz_chk'")
    local s = q("SELECT (SELECT count(*) FROM sessions WHERE username = 'zz_chk') AS s, (SELECT count(*) FROM group_requests WHERE username = 'zz_chk') AS r")
    check("deleting a user removes their logins and requests", s and s[1].s == 0 and s[1].r == 0, s and cjson.encode(s[1]))
    local o = q("SELECT owner FROM tiddlers WHERE title = $1", TRICKY)
    check("...but their tiddler keeps the owner name (admin panel: deleted user)", o and o[1].owner == "zz_chk")

    return false      -- roll everything back
end)
check("db.transaction: returning false rolls back", ok == nil and terr == "transaction cancelled", terr)
local left = db.queryOne("SELECT (SELECT count(*) FROM groups WHERE name LIKE 'zz-chk%') + (SELECT count(*) FROM users WHERE username LIKE 'zz_chk%') + (SELECT count(*) FROM tiddlers WHERE title LIKE 'zz_chk%') AS n")
check("...nothing of the checks is left in the database", left and left.n == 0, left and left.n)

-- ---- a committed transaction ----
local cok = db.transaction(function(q)
    q("INSERT INTO audit_log (actor, action) VALUES ('zz_db_check', 'commit test')")
    return true
end)
local c = db.queryOne("SELECT count(*) AS n FROM audit_log WHERE actor = 'zz_db_check'")
check("db.transaction: returning true commits", cok == true and c and c.n == 1, c and c.n)
db.query("DELETE FROM audit_log WHERE actor = 'zz_db_check'")

-- an error inside the function: rolled back, error reported, nothing thrown
local eok, eerr = db.transaction(function(q)
    q("INSERT INTO audit_log (actor, action) VALUES ('zz_db_check', 'error test')")
    error("simulated failure")
end)
local e = db.queryOne("SELECT count(*) AS n FROM audit_log WHERE actor = 'zz_db_check'")
check("db.transaction: an error rolls back and is returned", eok == nil and tostring(eerr):find("simulated failure") ~= nil and e and e.n == 0, eerr)

print("")
if failed == 0 then
    print("ALL " .. passed .. " CHECKS PASSED")
else
    print(failed .. " CHECK(S) FAILED, " .. passed .. " passed")
    os.exit(1)
end
