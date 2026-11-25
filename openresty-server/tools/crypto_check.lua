-- crypto_check - proves that lib/crypto.lua makes EXACTLY the same password hashes as
-- the Node server, so users moved from the Node server keep their passwords.
--
-- Run in WSL, inside the openresty-server folder (no server needs to be running):
--     tools/run.sh tools/crypto_check.lua
-- Also check a real password stored by the Node server:
--     tools/run.sh tools/crypto_check.lua ../tmp/access-users/users.json admin admin-pass-123
--
-- Expected last line: ALL <n> CHECKS PASSED

local crypto = require("crypto")
local str = require("resty.string")
local cjson = require("cjson.safe")

local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print("PASS " .. name)
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or ""))
    end
end

-- Made with Node: crypto.pbkdf2Sync(password, salt, iterations, length, 'sha256')
local VECTORS = {
    { "password", "salt", 1, 32, "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b" },
    { "password", "salt", 20000, 32, "2a6a4f0832d046838f4a22cbadc94dff08a5bcc328467ee3cade8db8c5d93b87" },
    -- RFC 7914 test vector (64 bytes = two blocks)
    { "passwd", "salt", 1, 64, "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783" },
    -- password longer than 64 bytes (hashed first, as HMAC requires)
    { string.rep("x", 100), "long password key", 3, 32, "ef2d4c0814b85ff331c2cb13298899698cd84f2f823dc32176cceec114c883a2" },
    -- non-English characters (UTF-8 bytes)
    { "pässwörd €", "sält", 100, 32, "a0b091683ad55a788806425be80bf7ac83c37b2e21d1ef860b9668d2f4b88333" },
}

for _, v in ipairs(VECTORS) do
    local got = str.to_hex(crypto.pbkdf2(v[1], v[2], v[3], v[4]))
    check(("pbkdf2 same as Node: %q, %d iterations, %d bytes"):format(#v[1] > 20 and (v[1]:sub(1, 8) .. "...") or v[1], v[3], v[4]),
        got == v[5], got)
end

-- A complete stored hash made by the Node server (password admin-pass-123)
local NODE_HASH = "pbkdf2$20000$10e71204891d68b21a49ec1079527728$c45e934b37eecf45684e8f7bd5bc6c44a6f552ed5c79e79f8ffa287c77c53d26"
check("a hash made by the Node server: right password accepted", crypto.verifyPassword("admin-pass-123", NODE_HASH))
check("a hash made by the Node server: wrong password refused", not crypto.verifyPassword("admin-pass-124", NODE_HASH))

-- Our own hashes
local h = crypto.hashPassword("alice-pass-1")
check("hashPassword format pbkdf2$20000$<32 hex>$<64 hex>", h:match("^pbkdf2%$20000%$%x+%$%x+$") ~= nil and #h == 7 + 6 + 32 + 1 + 64, h)
check("hashPassword: right password verifies", crypto.verifyPassword("alice-pass-1", h))
check("hashPassword: wrong password refused", not crypto.verifyPassword("alice-pass-2", h))
check("hashPassword: two hashes of one password differ (random salt)", crypto.hashPassword("alice-pass-1") ~= h)
check("malformed hashes are refused, no error", not crypto.verifyPassword("x", "pbkdf2$abc$00$11")
    and not crypto.verifyPassword("x", "sha1$1$00$11") and not crypto.verifyPassword("x", nil)
    and not crypto.verifyPassword("x", "pbkdf2$20000$zz$" .. string.rep("0", 64))
    and not crypto.verifyPassword("x", "pbkdf2$20000$00$0011"))

check("sha256hex (how login tokens are stored)", crypto.sha256hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

local t1, t2 = crypto.newToken(), crypto.newToken()
check("newToken: 64 hex characters, different each time", t1:match("^%x+$") ~= nil and #t1 == 64 and t1 ~= t2, t1)

-- Optional: a real users.json from the Node server
if arg[1] then
    local file, user, password = arg[1], arg[2], arg[3]
    local f = io.open(file, "rb")
    if not f then
        check("read " .. file, false, "file not found")
    else
        local data = cjson.decode(f:read("*a"))
        f:close()
        local record = data and data.users and user and data.users[user:lower()]
        if not record then
            check("user " .. tostring(user) .. " in " .. file, false, "no such user")
        else
            check("users.json: password of " .. user .. " (stored by Node) verifies in Lua",
                crypto.verifyPassword(password or "", record.passwordHash))
        end
    end
end

print("")
if failed == 0 then
    print("ALL " .. passed .. " CHECKS PASSED")
else
    print(failed .. " CHECK(S) FAILED, " .. passed .. " passed")
    os.exit(1)
end
