/**
 * context - what every test suite gets: HTTP calls, checks, logins, clean-up.
 *
 * The tests talk to the server ONLY over HTTP, so the same suites can check this Node
 * server and the later OpenResty + PostgreSQL server. No npm packages (Node 18+ fetch).
 *
 *   t.call(method, path, opts)  -> { status, headers, json, text, data, msg }
 *        opts: token (Bearer), key (X-API-Key), body (JSON), rawBody (string),
 *              headers (extra), redirect ('manual' to see redirects)
 *   t.check(name, condition, detail)   PASS / FAIL line
 *   t.skip(name, reason)               SKIP line (not counted as failure)
 *   t.login(user, password)            token or null
 *   t.adminLogin()                     token of the configured administrator (throws if not possible)
 *   t.onCleanup(fn)                    run at the end of the suite, also after an error
 *   t.enc                              encodeURIComponent
 *   t.mode                             'apikey' | 'users'   (from GET /health)
 *   t.health                           DATA of GET /health
 *   t.fileStorage                      true when the server stores tiddlers as files
 *                                      (/health "storage" missing or "files")
 *   t.config                           { url, admin, password, apiKey, quiet }
 */

function createContext(config, health, suiteName) {
	const counts = { passed: 0, failed: 0, skipped: 0, failures: [] };
	const cleanups = [];

	async function call(method, path, opts) {
		opts = opts || {};
		const h = Object.assign({}, opts.headers || {});
		if (opts.token) h['Authorization'] = 'Bearer ' + opts.token;
		if (opts.key) h['X-API-Key'] = opts.key;
		let payload;
		if (opts.rawBody !== undefined) { payload = opts.rawBody; h['Content-Type'] = 'application/json'; }
		else if (opts.body !== undefined) { payload = JSON.stringify(opts.body); h['Content-Type'] = 'application/json'; }
		const res = await fetch(config.url + path, { method, headers: h, body: payload, redirect: opts.redirect || 'follow' });
		const text = await res.text();
		let json = null;
		try { json = JSON.parse(text); } catch (e) { /* not JSON */ }
		return { status: res.status, headers: res.headers, json, text, data: json ? json.DATA : undefined, msg: json ? json.MSG : undefined };
	}

	function check(name, condition, detail) {
		if (condition) {
			counts.passed++;
			if (!config.quiet) console.log('  PASS ' + name);
		} else {
			counts.failed++;
			const line = name + (detail !== undefined ? ' -> ' + safeJson(detail) : '');
			counts.failures.push(line);
			console.log('  FAIL ' + line);
		}
		return !!condition;
	}

	function skip(name, reason) {
		counts.skipped++;
		if (!config.quiet) console.log('  SKIP ' + name + (reason ? ' (' + reason + ')' : ''));
	}

	async function login(user, password) {
		const r = await call('POST', '/api/login', { body: { username: user, password } });
		return r.status === 200 && r.data ? r.data.token : null;
	}

	async function adminLogin() {
		const token = await login(config.admin, config.password);
		if (!token) throw new Error('cannot log in as administrator "' + config.admin + '" (use --admin / --password)');
		return token;
	}

	const storage = health && health.storage ? health.storage : 'files';

	return {
		name: suiteName,
		config,
		health,
		mode: health ? health.authMode : undefined,
		fileStorage: storage === 'files',
		enc: encodeURIComponent,
		call,
		check,
		skip,
		login,
		adminLogin,
		onCleanup: fn => cleanups.push(fn),
		_counts: counts,
		_cleanups: cleanups
	};
}

// Envelope every reply must have: {RESP, CODE, MSG, DATA, META.request_id (32 hex)}
// A success is RESP "OK" on the Node server and "SUCCESS" on the OpenResty server
// (house response.lua); both are accepted where the tests ask for 'OK'.
function isEnvelope(r, resp, code) {
	const respOk = r.json && (r.json.RESP === resp || (resp === 'OK' && r.json.RESP === 'SUCCESS'));
	return !!(r.json && respOk && r.json.CODE === code &&
		typeof r.json.MSG === 'string' && 'DATA' in r.json &&
		r.json.META && typeof r.json.META.request_id === 'string' && /^[0-9a-f]{32}$/.test(r.json.META.request_id));
}

function safeJson(v) {
	try {
		const s = JSON.stringify(v);
		return s && s.length > 400 ? s.slice(0, 400) + '...' : s;
	} catch (e) {
		return String(v);
	}
}

module.exports = { createContext, isEnvelope };
