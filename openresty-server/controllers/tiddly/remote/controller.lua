-- TiddlyWiki remote storage - route table (house controller shape)
-- An ordered list of { uri = <Lua pattern>, handler = function(path) ... return true end }.
-- Node counterpart: access-server/controllers/tiddly/remote/controller.js
--
-- root.lua runs the FIRST route whose pattern matches the URL path, so:
--   - put more specific routes first ("/api/tiddlers/<title>" before "/api/tiddlers")
--   - anchor every pattern with ^ and $
--   - in Lua patterns "-" is special: write "%-" (e.g. "^/api/me/tiddler%-groups$")
-- HTTP methods are chosen inside the route with request.dispatch(), not in root.lua.
-- Replies go through response.success(...) / response.error(code, msg), which return true.
--
-- Step 12b: /health only. The API routes follow in steps 12c-12f.

local health = require("controllers.tiddly.remote.handlers.health")

local M = {
    -- Health check (no login needed)
    {
        uri = "^/health$",
        handler = health.handle,
    },
}

return M
