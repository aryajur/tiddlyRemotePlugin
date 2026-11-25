-- crypto - password hashing and random tokens
-- Node counterpart: access-server/lib/crypto.js
-- Uses lua-resty-openssl (installed by the house install_openresty.sh / opm).
--
-- Password hash format - IDENTICAL to the Node server, so users moved from the Node
-- server (users.json) keep their passwords:
--
--     pbkdf2$<iterations>$<salt as hex>$<hash as hex>
--     e.g. pbkdf2$20000$9f3c...(32 hex)$a81b...(64 hex)
--
--     PBKDF2-HMAC-SHA256, 20,000 iterations, 16-byte random salt, 32-byte result.
--
--     crypto.hashPassword(password)           -> string to store
--     crypto.verifyPassword(password, stored) -> true / false
--     crypto.burnTime(password)               -> same time as a real check (unknown user)
--     crypto.newToken()                       -> 64 hex characters (login token)
--     crypto.sha256hex(text)                  -> 64 hex characters (how tokens are stored)
--     crypto.pbkdf2(password, salt, iterations, length) -> raw bytes (used by the checks)
--
-- tools/crypto_check.lua compares the results with hashes made by Node.

local kdf = require("resty.openssl.kdf")
local rand = require("resty.openssl.rand")
local digest = require("resty.openssl.digest")
local str = require("resty.string")
local bit = require("bit")

local M = {}

M.ITERATIONS = 20000
local SALT_BYTES = 16
local KEY_BYTES = 32

-- PBKDF2-HMAC-SHA256, the same bytes as Node's crypto.pbkdf2Sync(..., 'sha256')
function M.pbkdf2(password, salt, iterations, length)
    local out, err = kdf.derive({
        type = kdf.PBKDF2,
        md = "sha256",
        pass = tostring(password),
        salt = salt,
        pbkdf2_iter = iterations,
        outlen = length,
    })
    if not out then error("pbkdf2 failed: " .. tostring(err)) end
    return out
end

local function fromHex(h)
    if type(h) ~= "string" or #h % 2 ~= 0 or h:find("[^0-9a-fA-F]") then return nil end
    return (h:gsub("..", function(x) return string.char(tonumber(x, 16)) end))
end

local function randomBytes(n)
    local b, err = rand.bytes(n)
    if not b or #b ~= n then error("no random bytes available: " .. tostring(err)) end
    return b
end

-- Store this, never the password itself
function M.hashPassword(password)
    local salt = randomBytes(SALT_BYTES)
    local hash = M.pbkdf2(password, salt, M.ITERATIONS, KEY_BYTES)
    return "pbkdf2$" .. M.ITERATIONS .. "$" .. str.to_hex(salt) .. "$" .. str.to_hex(hash)
end

-- Constant-time comparison: the time taken does not reveal how many bytes matched
local function sameBytes(a, b)
    if #a ~= #b then return false end
    local diff = 0
    for i = 1, #a do diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i))) end
    return diff == 0
end

-- true if password matches the stored hash; false for a wrong password or a malformed hash
function M.verifyPassword(password, stored)
    if type(stored) ~= "string" then return false end
    local iterations, saltHex, hashHex = stored:match("^pbkdf2%$(%d+)%$([0-9a-fA-F]*)%$([0-9a-fA-F]+)$")
    iterations = tonumber(iterations)
    if not iterations or iterations < 1 then return false end
    local salt, expected = fromHex(saltHex), fromHex(hashHex)
    if not salt or not expected or #expected ~= KEY_BYTES then return false end
    return sameBytes(M.pbkdf2(password, salt, iterations, KEY_BYTES), expected)
end

-- Spend the same time as a real check (used when the username does not exist,
-- so response times do not reveal which usernames exist)
local DUMMY_SALT = string.rep("\1", SALT_BYTES)
function M.burnTime(password)
    M.pbkdf2(password or "", DUMMY_SALT, M.ITERATIONS, KEY_BYTES)
end

-- 64 hex characters (32 random bytes) - login session token
function M.newToken()
    return str.to_hex(randomBytes(32))
end

-- SHA-256 as hex: login tokens are stored only as this hash in the sessions table,
-- so a copy of the database does not contain usable tokens
function M.sha256hex(text)
    local d = digest.new("sha256")
    d:update(text)
    return str.to_hex(d:final())
end

return M
