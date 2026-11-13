/**
 * Route table for the tiddly/remote domain - the same shape root.lua expects:
 * an ordered list of { uri = <pattern>, handler = <function> }.
 *
 * root.js runs the FIRST route whose pattern matches the URL path, so:
 *   - put more specific routes first ("/api/tiddlers/<title>" before "/api/tiddlers")
 *   - anchor every pattern with ^ and $
 * HTTP methods are chosen inside the route with request.dispatch(), not in root.js.
 *
 * Lua port: the same list with Lua patterns, e.g. "^/api/tiddlers/.+$"
 * (escape "-" as "%-" in Lua patterns).
 */
const auth = require('../../../lib/auth');
const request = require('../../../lib/request');
const health = require('./handlers/health');
const session = require('./handlers/session');
const admin = require('./handlers/admin');
const account = require('./handlers/account');
const groups = require('./handlers/groups');
const tiddlers = require('./handlers/tiddlers');
const search = require('./handlers/search');

// Admin routes: administrators only, AUTH_MODE=users only
const adminRoute = methods => auth.adminOnly(admin.usersModeOnly(request.dispatch(methods)));

module.exports = [
	{ uri: /^\/health$/,           handler: health.handle },

	// Login (step 04). setup and login need no login themselves.
	{ uri: /^\/api\/setup$/,       handler: request.dispatch({ POST: session.setup }) },
	{ uri: /^\/api\/login$/,       handler: request.dispatch({ POST: session.login }) },
	{ uri: /^\/api\/logout$/,      handler: auth.required(request.dispatch({ POST: session.logout })) },
	{ uri: /^\/api\/me$/,          handler: auth.required(request.dispatch({ GET: session.me })) },

	// My access (step 07b): what the logged-in user owns and can see; change groups of own tiddlers
	{ uri: /^\/api\/me\/access$/,         handler: auth.required(request.dispatch({ GET: account.access })) },
	{ uri: /^\/api\/me\/tiddler-groups$/, handler: auth.required(request.dispatch({ PUT: account.setMyTiddlerGroups })) },

	// Company groups and join requests (step 08b): see public groups, ask to join, withdraw
	{ uri: /^\/api\/me\/groups$/,              handler: auth.required(admin.usersModeOnly(request.dispatch({ GET: groups.list }))) },
	{ uri: /^\/api\/me\/group-requests$/,      handler: auth.required(admin.usersModeOnly(request.dispatch({ POST: groups.create }))) },
	{ uri: /^\/api\/me\/group-requests\/[^/]+$/, handler: auth.required(admin.usersModeOnly(request.dispatch({ DELETE: groups.cancel }))) },

	// Admin API (step 07)
	{ uri: /^\/api\/admin\/users$/,         handler: adminRoute({ GET: admin.listUsers, POST: admin.createUser }) },
	{ uri: /^\/api\/admin\/users\/[^/]+$/,  handler: adminRoute({ PUT: admin.updateUser, DELETE: admin.deleteUser }) },
	{ uri: /^\/api\/admin\/groups$/,        handler: adminRoute({ GET: admin.listGroups, POST: admin.createGroup }) },
	{ uri: /^\/api\/admin\/groups\/[^/]+$/, handler: adminRoute({ PUT: admin.updateGroup, DELETE: admin.deleteGroup }) },
	{ uri: /^\/api\/admin\/tiddlers$/,      handler: adminRoute({ GET: admin.listTiddlers }) },
	{ uri: /^\/api\/admin\/tiddler-groups$/, handler: adminRoute({ PUT: admin.setTiddlerGroups }) },
	{ uri: /^\/api\/admin\/tiddler-owner$/,  handler: adminRoute({ PUT: admin.setTiddlerOwner }) },
	{ uri: /^\/api\/admin\/group-requests$/,        handler: adminRoute({ GET: admin.listRequests }) },
	{ uri: /^\/api\/admin\/group-requests\/[^/]+$/, handler: adminRoute({ PUT: admin.decideRequest }) },

	// Tiddlers
	{ uri: /^\/api\/search$/,      handler: auth.required(request.dispatch({ GET: search.handle })) },
	{ uri: /^\/api\/tiddlers\/.+$/, handler: auth.required(request.dispatch({
		GET: tiddlers.get,
		PUT: tiddlers.put,
		DELETE: tiddlers.remove
	})) },
	{ uri: /^\/api\/tiddlers$/,    handler: auth.required(request.dispatch({ GET: tiddlers.list })) }
];
