/**
 * login - first-administrator setup, login, tokens, logout, disabled and deleted users.
 * (was verify/login_check.js, step 04; now through the admin API instead of users.json)
 *
 * On a server WITHOUT users (empty data folder / database) it tests the setup and
 * creates the first administrator with --admin / --password.
 * Two checks look at users.json directly: they run only when the server stores files
 * and the data folder is on this computer (otherwise SKIP).
 */
const fs = require('fs');
const path = require('path');
const nodeCrypto = require('crypto');

const GROUP = 'zz-l-hr';
const USERS = ['zz_l_alice', 'zz_l_bob', 'zz_l_ext'];

// Same format the server uses: pbkdf2$<iterations>$<salt hex>$<hash hex>
function independentHash(password) {
	const salt = nodeCrypto.randomBytes(16);
	const hash = nodeCrypto.pbkdf2Sync(password, salt, 20000, 32, 'sha256');
	return 'pbkdf2$20000$' + salt.toString('hex') + '$' + hash.toString('hex');
}

async function run(t) {
	const { check } = t;
	const ADMIN = t.config.admin, ADMIN_PASS = t.config.password;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	let adminToken;

	const clean = async () => {
		const tok = adminToken || await t.login(ADMIN, ADMIN_PASS);
		if (!tok) return;
		await call('DELETE', '/api/tiddlers/' + t.enc('zz_l_check'), tok);
		for (const u of USERS) await call('DELETE', '/api/admin/users/' + u, tok);
		await call('DELETE', '/api/admin/groups/' + GROUP + '?force=true', tok);
	};
	t.onCleanup(clean);

	// ---- no login ----
	let r = await call('GET', '/api/tiddlers');
	check('no token: 401 "Login required"', r.status === 401 && r.msg === 'Login required', r.json);
	r = await t.call('GET', '/api/tiddlers', { key: t.config.apiKey });
	check('API key alone is NOT accepted in users mode: 401', r.status === 401, r.json);

	// ---- first-time setup ----
	if (t.health.setupRequired === true) {
		r = await call('POST', '/api/login', null, { username: ADMIN, password: ADMIN_PASS });
		check('login before any user exists: 401', r.status === 401, r.json);
		r = await call('POST', '/api/setup', null, { username: ADMIN, password: 'short' });
		check('setup with short password: 400', r.status === 400 && /at least 8/.test(r.msg), r.json);
		r = await call('POST', '/api/setup', null, { username: 'a b', password: ADMIN_PASS });
		check('setup with invalid username: 400', r.status === 400 && /Username/.test(r.msg), r.json);
		r = await t.call('POST', '/api/setup', { rawBody: '{oops' });
		check('setup with invalid JSON: 400', r.status === 400, r.json);
		r = await call('POST', '/api/setup', null, { username: ADMIN, password: ADMIN_PASS });
		check('setup: 200, first administrator created', r.status === 200 && r.data.user.isAdmin === true, r.json);
		check('setup: returns a 64-hex token', !!r.data && /^[0-9a-f]{64}$/.test(r.data.token), r.data);
		check('setup: reply has NO password hash', r.text.indexOf('pbkdf2') === -1 && r.text.indexOf('passwordHash') === -1);
		adminToken = r.data && r.data.token;
		r = await call('POST', '/api/setup', null, { username: 'second', password: 'second-pass-1' });
		check('setup again: 409 (only once)', r.status === 409, r.json);
		r = await call('GET', '/health');
		check('health: setupRequired now false', r.data.setupRequired === false, r.data);
	} else {
		r = await call('POST', '/api/setup', null, { username: 'second', password: 'second-pass-1' });
		check('setup when users exist: 409', r.status === 409, r.json);
	}

	// ---- login ----
	r = await call('POST', '/api/login', null, { username: ADMIN, password: 'wrong-password' });
	check('wrong password: 401 "Invalid username or password"', r.status === 401 && r.msg === 'Invalid username or password', r.json);
	const wrongPassMsg = r.msg;
	r = await call('POST', '/api/login', null, { username: 'nobody-here', password: 'whatever-123' });
	check('unknown user: SAME reply as wrong password', r.status === 401 && r.msg === wrongPassMsg, r.json);
	r = await call('POST', '/api/login', null, { username: ADMIN });
	check('missing password: 400', r.status === 400, r.json);
	r = await call('GET', '/api/login');
	check('GET /api/login: 405', r.status === 405, r.json);
	r = await call('POST', '/api/login', null, { username: ADMIN.toUpperCase(), password: ADMIN_PASS });
	check('login (username in upper case works): 200 with 64-hex token', r.status === 200 && /^[0-9a-f]{64}$/.test(r.data.token), r.json);
	if (r.status !== 200) throw new Error('cannot log in as administrator "' + ADMIN + '" (use --admin / --password)');
	check('login: reply has expiresIn and NO password hash', r.data.expiresIn > 0 && r.text.indexOf('pbkdf2') === -1);
	const token = r.data.token;
	if (!adminToken) adminToken = await t.login(ADMIN, ADMIN_PASS);   // a second login of the same user

	// ---- logged in ----
	r = await call('GET', '/api/me', token);
	check('me: username and isAdmin', r.status === 200 && r.data.username === ADMIN && r.data.isAdmin === true, r.json);
	r = await call('GET', '/api/tiddlers', token);
	check('tiddler list with token: 200', r.status === 200 && Array.isArray(r.data), r.json);
	r = await call('PUT', '/api/tiddlers/zz_l_check', token, { text: 'hello' });
	check('PUT with token: 200', r.status === 200, r.json);
	r = await call('GET', '/api/tiddlers/zz_l_check', token);
	check('GET with token: 200', r.status === 200 && r.data.text === 'hello', r.json);
	r = await call('DELETE', '/api/tiddlers/zz_l_check', token);
	check('DELETE with token: 200', r.status === 200, r.json);
	r = await call('GET', '/api/me', 'f'.repeat(64));
	check('made-up token: 401 "Session expired or invalid"', r.status === 401 && /Session expired or invalid/.test(r.msg), r.json);

	// ---- a normal user ----
	await clean();
	await call('POST', '/api/admin/groups', token, { name: GROUP, visibility: 'public' });
	r = await call('POST', '/api/admin/users', token, { username: 'zz_l_alice', password: 'alice-pass-1', groups: [GROUP] });
	check('administrator creates a normal user', r.status === 200, r.json);
	let alice = await t.login('zz_l_alice', 'alice-pass-1');
	check('normal user logs in', !!alice);
	r = await call('GET', '/api/me', alice);
	check('me (normal user): not admin, groups [' + GROUP + '], default ' + GROUP, r.status === 200 && r.data.isAdmin === false &&
		JSON.stringify(r.data.groups) === JSON.stringify([GROUP]) && r.data.defaultGroup === GROUP, r.data);

	// ---- disable takes effect immediately ----
	await call('PUT', '/api/admin/users/zz_l_alice', token, { disabled: true });
	r = await call('GET', '/api/me', alice);
	check('disabled user: existing token stops working at once (401)', r.status === 401, r.json);
	r = await call('POST', '/api/login', null, { username: 'zz_l_alice', password: 'alice-pass-1' });
	check('disabled user: login refused (403 "disabled")', r.status === 403 && /disabled/.test(r.msg), r.json);

	// ---- deleted user ----
	await call('POST', '/api/admin/users', token, { username: 'zz_l_bob', password: 'bob-pass-123' });
	const bob = await t.login('zz_l_bob', 'bob-pass-123');
	await call('DELETE', '/api/admin/users/zz_l_bob', token);
	r = await call('GET', '/api/me', bob);
	check('deleted user: token stops working (401)', !!bob && r.status === 401, r.json);

	// ---- password storage (files on this computer only) ----
	const usersFile = t.fileStorage && t.health.dataDir ? path.join(t.health.dataDir, 'users.json') : null;
	if (usersFile && fs.existsSync(usersFile)) {
		const text = fs.readFileSync(usersFile, 'utf8');
		const stored = JSON.parse(text);
		const rec = stored.users[ADMIN];
		check('users.json: password stored as pbkdf2$20000$<32 hex>$<64 hex>', !!rec &&
			/^pbkdf2\$20000\$[0-9a-f]{32}\$[0-9a-f]{64}$/.test(rec.passwordHash), rec && rec.passwordHash);
		check('users.json: the plain password appears nowhere', text.indexOf(ADMIN_PASS) === -1);
		// a hash made OUTSIDE the server must work (users.json moves to other servers unchanged)
		stored.users['zz_l_ext'] = { passwordHash: independentHash('ext-pass-123'), groups: [], defaultGroup: null, isAdmin: false, disabled: false };
		fs.writeFileSync(usersFile, JSON.stringify(stored, null, 2));
		const ext = await t.login('zz_l_ext', 'ext-pass-123');
		check('externally made pbkdf2 hash logs in (same format everywhere)', !!ext);
	} else {
		t.skip('password hash format in users.json', 'data is not in files on this computer');
		t.skip('externally made pbkdf2 hash logs in', 'data is not in files on this computer');
	}

	// ---- logout ----
	r = await call('POST', '/api/logout', token);
	check('logout: 200', r.status === 200, r.json);
	r = await call('GET', '/api/me', token);
	check('after logout: same token rejected (401)', r.status === 401, r.json);
	r = await call('POST', '/api/logout');
	check('logout without token: 401', r.status === 401, r.json);
	r = await call('GET', '/api/me', adminToken);
	check('other login of the same user still valid', r.status === 200, r.json);
}

module.exports = { name: 'login', modes: ['users'], description: 'setup, login, tokens, logout, disabled/deleted users', run };
