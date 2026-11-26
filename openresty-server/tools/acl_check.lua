-- acl_check - the access rules of acl.lua, checked without a server or database
-- (the same rules and messages as the Node server's lib/acl.js).
--
-- Run in WSL, inside the openresty-server folder:
--     tools/run.sh tools/acl_check.lua
-- Expected last line: ALL <n> CHECKS PASSED

-- A fake settings module, so both UNGROUPED_POLICY values can be checked
local policy = "admin"
package.loaded["settings"] = { get = function(name) if name == "UNGROUPED_POLICY" then return policy end end }
local acl = require("acl")

local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then passed = passed + 1; print("PASS " .. name)
    else failed = failed + 1; print("FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or "")) end
end
local function list(t) return table.concat(t or {}, ",") end
local function user(name, groups, def, admin)
    local set = {}
    for _, g in ipairs(groups) do set[g] = true end
    return { username = name, groups = groups, groupSet = set, defaultGroup = def, isAdmin = admin == true }
end

local admin = user("boss", {}, nil, true)
local hr = user("ann", { "hr" }, "hr")
local both = user("bob", { "hr", "eng" }, "eng")
local none = user("nobody", {}, nil)

-- canAccess
check("member of a group can access its tiddler", acl.canAccess(hr, { groups = { "hr" } }))
check("no shared group -> no access", not acl.canAccess(hr, { groups = { "eng" } }))
check("one shared group of several is enough", acl.canAccess(hr, { groups = { "eng", "hr" } }))
check("administrator can access everything", acl.canAccess(admin, { groups = { "eng" } }))
check("no group + policy admin -> normal user cannot access", not acl.canAccess(hr, { groups = {} }))
policy = "everyone"
check("no group + policy everyone -> every user can access", acl.canAccess(none, { groups = {} }))
policy = "admin"
check("no user -> no access", not acl.canAccess(nil, { groups = {} }))

-- cleanGroups
check("cleanGroups: lower case, trimmed, invalid and duplicates removed",
    list(acl.cleanGroups({ " HR ", "hr", "eng", "bad name!", 5, "x" })) == "hr,eng", list(acl.cleanGroups({ " HR ", "hr", "eng", "bad name!", 5, "x" })))

-- groupsForNew
check("new, admin: exactly what was asked", list(acl.groupsForNew(admin, { "eng", "sales" })) == "eng,sales")
check("new, admin: nothing asked -> no group (admin-only)", #acl.groupsForNew(admin, nil) == 0)
check("new, user: own requested groups only", list(acl.groupsForNew(both, { "hr", "sales" })) == "hr")
check("new, user: nothing (allowed) asked -> default group", list(acl.groupsForNew(both, { "sales" })) == "eng")
check("new, user without default -> first group", list(acl.groupsForNew(user("c", { "x1", "x2" }), nil)) == "x1")
check("new, user in no group -> none", #acl.groupsForNew(none, nil) == 0)

-- ownership
local mine = { owner = "ann", groups = { "hr", "board" } }
check("isOwner", acl.isOwner(hr, mine) and not acl.isOwner(both, mine))
check("owner may delete", acl.deleteProblem(hr, mine) == nil)
check("admin may delete", acl.deleteProblem(admin, mine) == nil)
local p = acl.deleteProblem(both, mine)
check('member may not delete: 403 Only the owner ("ann") ...', p and p.status == 403 and p.error:find('"ann"', 1, true) ~= nil, p and p.error)
p = acl.deleteProblem(both, { groups = { "hr" } })
check("no owner: only an administrator", p and p.error == "Only an administrator can delete this tiddler (it has no owner)", p and p.error)

-- groupsForChange
local r = acl.groupsForChange(admin, mine, { "eng" })
check("change, admin: exactly what was asked", r.groups and list(r.groups) == "eng")
r = acl.groupsForChange(both, mine, { "eng" })
check("change, not owner: 403", r.status == 403)
r = acl.groupsForChange(hr, mine, { "eng" })
check("change, owner choosing a group they are not in: 400", r.status == 400 and r.error:find("not: eng", 1, true) ~= nil, r.error)
r = acl.groupsForChange(hr, mine, { "hr" })
check("change, owner: groups they are not in (board) are kept", r.groups and list(r.groups) == "hr,board", r.groups and list(r.groups))
r = acl.groupsForChange(hr, { owner = "ann", groups = { "hr" } }, {})
check("change, owner removing every group: 400 Choose at least one group", r.status == 400 and r.error == "Choose at least one group")

-- sameGroups, visibleGroups
check("sameGroups ignores order and case", acl.sameGroups({ "HR", "eng" }, { "eng", "hr" }))
check("sameGroups sees a difference", not acl.sameGroups({ "hr" }, { "hr", "eng" }))
local defs = { hr = { visibility = "private" }, pub = { visibility = "public" }, board = { visibility = "admin" }, old = {} }
check("visibleGroups: own + public (+ old groups without visibility = public)",
    list(acl.visibleGroups(hr, { "hr", "pub", "board", "old", "missing" }, defs)) == "hr,pub,old",
    list(acl.visibleGroups(hr, { "hr", "pub", "board", "old", "missing" }, defs)))
check("visibleGroups: administrator sees all", #acl.visibleGroups(admin, { "hr", "pub", "board" }, defs) == 3)

print("")
if failed == 0 then
    print("ALL " .. passed .. " CHECKS PASSED")
else
    print(failed .. " CHECK(S) FAILED, " .. passed .. " passed")
    os.exit(1)
end
