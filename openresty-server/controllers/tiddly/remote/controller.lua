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
-- Step 12d: + My access, company groups / join requests and the admin API - every
-- endpoint of the Node server (users mode).

local auth = require("auth")
local request = require("request")
local health = require("controllers.tiddly.remote.handlers.health")
local session = require("controllers.tiddly.remote.handlers.session")
local tiddlers = require("controllers.tiddly.remote.handlers.tiddlers")
local search = require("controllers.tiddly.remote.handlers.search")
local account = require("controllers.tiddly.remote.handlers.account")
local admin = require("controllers.tiddly.remote.handlers.admin")
local groups = require("controllers.tiddly.remote.handlers.groups")
local wiki = require("controllers.tiddly.remote.handlers.wiki")

-- Admin routes: administrators only
local function adminRoute(methods)
    return auth.adminOnly(request.dispatch(methods))
end

local M = {
    -- Health check (no login needed)
    { uri = "^/health$", handler = health.handle },
    -- the ready-made wiki file for users (step 14c; no login: it holds no secrets)
    { uri = "^/wiki/download$", handler = request.dispatch({ GET = wiki.download }) },

    -- Login. setup and login need no login themselves.
    { uri = "^/api/setup$",  handler = request.dispatch({ POST = session.setup }) },
    { uri = "^/api/login$",  handler = request.dispatch({ POST = session.login }) },
    { uri = "^/api/logout$", handler = auth.required(request.dispatch({ POST = session.logout })) },
    { uri = "^/api/me$",     handler = auth.required(request.dispatch({ GET = session.me })) },

    -- My access: what the logged-in user owns and can see; change groups of own tiddlers
    { uri = "^/api/me/access$",          handler = auth.required(request.dispatch({ GET = account.access })) },
    { uri = "^/api/me/password$",        handler = auth.required(request.dispatch({ PUT = account.changePassword })) },
    { uri = "^/api/me/tiddler%-groups$", handler = auth.required(request.dispatch({ PUT = account.setMyTiddlerGroups })) },

    -- Company groups and join requests: see public groups, ask to join, withdraw
    { uri = "^/api/me/groups$",                 handler = auth.required(request.dispatch({ GET = groups.list })) },
    { uri = "^/api/me/group%-requests$",        handler = auth.required(request.dispatch({ POST = groups.create })) },
    { uri = "^/api/me/group%-requests/[^/]+$",  handler = auth.required(request.dispatch({ DELETE = groups.cancel })) },

    -- Admin API
    { uri = "^/api/admin/users$",          handler = adminRoute({ GET = admin.listUsers, POST = admin.createUser }) },
    { uri = "^/api/admin/users/[^/]+$",    handler = adminRoute({ PUT = admin.updateUser, DELETE = admin.deleteUser }) },
    { uri = "^/api/admin/groups$",         handler = adminRoute({ GET = admin.listGroups, POST = admin.createGroup }) },
    { uri = "^/api/admin/groups/[^/]+$",   handler = adminRoute({ PUT = admin.updateGroup, DELETE = admin.deleteGroup }) },
    { uri = "^/api/admin/tiddlers$",       handler = adminRoute({ GET = admin.listTiddlers }) },
    { uri = "^/api/admin/tiddler%-groups$", handler = adminRoute({ PUT = admin.setTiddlerGroups }) },
    { uri = "^/api/admin/tiddler%-owner$",  handler = adminRoute({ PUT = admin.setTiddlerOwner }) },
    { uri = "^/api/admin/group%-requests$",        handler = adminRoute({ GET = admin.listRequests }) },
    { uri = "^/api/admin/group%-requests/[^/]+$",  handler = adminRoute({ PUT = admin.decideRequest }) },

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
