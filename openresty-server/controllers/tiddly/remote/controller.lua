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
-- Step 12c: health, login (setup/login/logout/me), tiddlers and search.
-- The admin API, My access and company groups follow in steps 12d-12e.

local auth = require("auth")
local request = require("request")
local health = require("controllers.tiddly.remote.handlers.health")
local session = require("controllers.tiddly.remote.handlers.session")
local tiddlers = require("controllers.tiddly.remote.handlers.tiddlers")
local search = require("controllers.tiddly.remote.handlers.search")

local M = {
    -- Health check (no login needed)
    { uri = "^/health$", handler = health.handle },

    -- Login. setup and login need no login themselves.
    { uri = "^/api/setup$",  handler = request.dispatch({ POST = session.setup }) },
    { uri = "^/api/login$",  handler = request.dispatch({ POST = session.login }) },
    { uri = "^/api/logout$", handler = auth.required(request.dispatch({ POST = session.logout })) },
    { uri = "^/api/me$",     handler = auth.required(request.dispatch({ GET = session.me })) },

    -- Tiddlers
    { uri = "^/api/search$", handler = auth.required(request.dispatch({ GET = search.handle })) },
    { uri = "^/api/tiddlers/.+$", handler = auth.required(request.dispatch({
        GET = tiddlers.get,
        PUT = tiddlers.put,
        DELETE = tiddlers.remove,
    })) },
    { uri = "^/api/tiddlers$", handler = auth.required(request.dispatch({ GET = tiddlers.list })) },
}

return M
