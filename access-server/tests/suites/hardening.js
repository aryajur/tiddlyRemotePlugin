/**
 * hardening - step 10a features of the OpenResty server:
 *   - edit-conflict detection (tiddler "revision")
 *   - users change their own password (PUT /api/me/password)
 *   - limit on failed logins (username locked after LOGIN_MAX_FAILURES wrong passwords)
 *   - signed edits: modifier/creator of a saved tiddler are set by the server
 *     (only if /health lists "signedEdits"; otherwise SKIPPED)
 *
 * Runs only against a server whose /health lists these "features" (the OpenResty server);
 * the Node reference server does not have them, so there the suite is SKIPPED.
 * The test usernames for the login lock are new on every run, so a lock left from an
 * earlier run (15 minutes) never disturbs the next one.
 */
const GROUP = 'zz-h';
const RUN = Date.now().toString(36).slice(-6);
const LOCK_USER = 'zz_h_lock' + RUN, OTHER_USER = 'zz_h_oth' + RUN, PW_USER = 'zz_h_pw' + RUN, GHOST = 'zz_h_gh' + RUN;
const TITLES = ['zz_h_rev', 'zz_h_new', 'zz_h_sig'];

async function run(t) {
	const { check, enc } = t;
	const features = (t.health && t.health.features) || [];
	if (!['loginLimit', 'revisions', 'passwordChange'].every(f => features.indexOf(f) !== -1)) {
		t.skip('hardening checks', 'this server has no step 10a features (e.g. the Node reference server)');
		return;
	}
	const MAX = t.health.loginMaxFailures || 5;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const admin = await t.adminLogin();
	const clean = async () => {
		for (const x of TITLES) await call('DELETE', '/api/tiddlers/' + enc(x), admin);
		for (const u of [LOCK_USER, OTHER_USER, PW_USER]) await call('DELETE', '/api/admin/users/' + u, admin);
		await call('DELETE', '/api/admin/groups/' + GROUP + '?force=true', admin);
	};
	t.onCleanup(clean);
	await clean();
	await call('POST', '/api/admin/groups', admin, { name: GROUP, visibility: 'public' });
	for (const u of [LOCK_USER, OTHER_USER, PW_USER]) {
		await call('POST', '/api/admin/users', admin, { username: u, password: u + '-pass', groups: [GROUP] });
	}

	// ================= edit-conflict detection =================
	let r = await call('PUT', '/api/tiddlers/zz_h_rev', admin, { text: 'v1', groups: [GROUP] });
	check('new tiddler: revision 1 in the reply', r.status === 200 && r.data.tiddler.revision === 1, r.json);
	r = await call('GET', '/api/tiddlers/zz_h_rev', admin);
	check('GET shows the revision', r.status === 200 && r.data.revision === 1, r.data);
	r = await call('PUT', '/api/tiddlers/zz_h_rev', admin, { text: 'v2 by A', revision: 1 });
	check('save with the current revision: 200, revision 2', r.status === 200 && r.data.tiddler.revision === 2, r.json);
	r = await call('PUT', '/api/tiddlers/zz_h_rev', admin, { text: 'v2 by B', revision: 1, modifier: 'B' });
	check('save based on an OLD revision: 409 conflict with the current revision', r.status === 409 &&
		r.data && r.data.conflict === true && r.data.revision === 2 && /changed by/.test(r.msg), r.json);
	r = await call('GET', '/api/tiddlers/zz_h_rev', admin);
	check('...and the other change was NOT overwritten', r.data && r.data.text === 'v2 by A' && r.data.revision === 2, r.data);
	r = await call('PUT', '/api/tiddlers/zz_h_rev', admin, { text: 'v3 no revision' });
	check('save WITHOUT revision (older plugins): saved as before, revision 3', r.status === 200 && r.data.tiddler.revision === 3, r.json);
	r = await call('GET', '/api/tiddlers', admin);
	const entry = Array.isArray(r.data) && r.data.find(x => x.title === 'zz_h_rev');
	check('the list shows the revision too', !!entry && entry.revision === 3, entry);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_h_rev'], groups: [GROUP], mode: 'set' });
	r = await call('GET', '/api/tiddlers/zz_h_rev', admin);
	check('changing only the groups does not count as an edit (still revision 3)', r.data && r.data.revision === 3, r.data);
	r = await call('PUT', '/api/tiddlers/zz_h_new', admin, { text: 'new', revision: 42, groups: [GROUP] });
	check('a NEW tiddler with a revision in the request: stored, revision 1', r.status === 200 && r.data.tiddler.revision === 1, r.json);
	r = await call('GET', '/api/tiddlers/zz_h_new', admin);
	check('"revision" is never stored as a tiddler property', r.data && r.data.revision === 1 && !(r.data.extra), r.data);

	// ================= signed edits (modifier / creator set by the server) =================
	if (features.indexOf('signedEdits') === -1) {
		t.skip('signed edits', 'this server does not sign edits itself');
	} else {
		const ADMIN = t.config.admin.toLowerCase();
		r = await call('PUT', '/api/tiddlers/zz_h_sig', admin, { text: 'v1', groups: [GROUP], modifier: 'mallory', creator: 'mallory' });
		check('signed edits: a NEW tiddler is signed by the logged-in user, not the name sent', r.status === 200 &&
			r.data.tiddler.modifier === ADMIN && r.data.tiddler.creator === ADMIN, r.json);
		r = await call('GET', '/api/tiddlers/zz_h_sig', admin);
		check('signed edits: stored like that (modifier and creator)', r.data && r.data.modifier === ADMIN && r.data.creator === ADMIN, r.data);
		const member = await t.login(OTHER_USER, OTHER_USER + '-pass');
		r = await call('PUT', '/api/tiddlers/zz_h_sig', member, { text: 'v2 by member', modifier: ADMIN, creator: OTHER_USER });
		check('signed edits: another member\'s edit is signed with THEIR name; the creator stays', r.status === 200 &&
			r.data.tiddler.modifier === OTHER_USER && r.data.tiddler.creator === ADMIN, r.json);
		r = await call('GET', '/api/tiddlers', member);
		const sig = Array.isArray(r.data) && r.data.find(x => x.title === 'zz_h_sig');
		check('signed edits: the list shows the real modifier', !!sig && sig.modifier === OTHER_USER, sig);
		r = await call('PUT', '/api/tiddlers/zz_h_sig', admin, { text: 'v3', revision: 1 });
		check('signed edits: a conflict names the real last editor', r.status === 409 && r.msg.indexOf(OTHER_USER) !== -1, r.json);
	}

	// ================= own password change =================
	const s1 = await t.login(PW_USER, PW_USER + '-pass');
	const s2 = await t.login(PW_USER, PW_USER + '-pass');
	r = await call('PUT', '/api/me/password', s1, {});
	check('change password without the fields: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/me/password', s1, { currentPassword: 'wrong-pass-1', newPassword: 'brand-new-pass' });
	check('wrong current password: 400 (not 401, the user stays logged in)', r.status === 400 && /not correct/.test(r.msg), r.json);
	r = await call('PUT', '/api/me/password', s1, { currentPassword: PW_USER + '-pass', newPassword: 'short' });
	check('new password too short: 400', r.status === 400 && /at least 8/.test(r.msg), r.json);
	r = await call('PUT', '/api/me/password', s1, { currentPassword: PW_USER + '-pass', newPassword: PW_USER + '-pass' });
	check('new password same as the current one: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/me/password', s1, { currentPassword: PW_USER + '-pass', newPassword: 'brand-new-pass' });
	check('change own password: 200', r.status === 200 && r.data.changed === true, r.json);
	r = await call('GET', '/api/me', s1);
	check('...this login stays valid', r.status === 200, r.json);
	r = await call('GET', '/api/me', s2);
	check('...the other login of the same user ends (401)', r.status === 401, r.json);
	check('...the old password no longer works', !(await t.login(PW_USER, PW_USER + '-pass')));
	check('...the new password works', !!(await t.login(PW_USER, 'brand-new-pass')));
	r = await call('PUT', '/api/me/password');
	check('change password without login: 401', r.status === 401, r.json);

	// ================= limit on failed logins =================
	const tryLogin = (u, pw) => call('POST', '/api/login', null, { username: u, password: pw });
	let statuses = [];
	for (let i = 0; i < MAX; i++) statuses.push((await tryLogin(LOCK_USER, 'wrong-password')).status);
	check(MAX + ' wrong passwords: each 401', statuses.every(s => s === 401), statuses);
	r = await tryLogin(LOCK_USER, LOCK_USER + '-pass');
	check('then even the RIGHT password: 429 "Too many failed logins"', r.status === 429 && /Too many failed logins/.test(r.msg), r.json);
	r = await tryLogin(OTHER_USER, OTHER_USER + '-pass');
	check('another user is not affected', r.status === 200, r.json);
	statuses = [];
	for (let i = 0; i < MAX; i++) statuses.push((await tryLogin(GHOST, 'whatever-pass')).status);
	r = await tryLogin(GHOST, 'whatever-pass');
	check('an UNKNOWN username is locked the same way (nothing revealed)', statuses.every(s => s === 401) && r.status === 429, { statuses, last: r.status });
	r = await call('PUT', '/api/admin/users/' + LOCK_USER, admin, { password: 'reset-by-admin' });
	r = await tryLogin(LOCK_USER, 'reset-by-admin');
	check('an administrator resetting the password lifts the lock', r.status === 200, r.json);
	for (let i = 0; i < MAX - 1; i++) await tryLogin(OTHER_USER, 'wrong-password');
	await tryLogin(OTHER_USER, OTHER_USER + '-pass');
	for (let i = 0; i < MAX - 1; i++) await tryLogin(OTHER_USER, 'wrong-password');
	r = await tryLogin(OTHER_USER, OTHER_USER + '-pass');
	check('a successful login resets the count (no lock after 2 x ' + (MAX - 1) + ' failures)', r.status === 200, r.json);
	statuses = [];
	const s3 = await t.login(OTHER_USER, OTHER_USER + '-pass');
	for (let i = 0; i < MAX; i++) statuses.push((await call('PUT', '/api/me/password', s3, { currentPassword: 'wrong-pass-9', newPassword: 'another-pass-1' })).status);
	r = await call('PUT', '/api/me/password', s3, { currentPassword: OTHER_USER + '-pass', newPassword: 'another-pass-1' });
	check('wrong current passwords count too: then 429', statuses.every(s => s === 400) && r.status === 429, { statuses, last: r.status });
}

module.exports = { name: 'hardening', modes: ['users'], description: 'edit conflicts, own password change, failed-login limit (OpenResty)', run };
