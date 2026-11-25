/**
 * requests - group visibility (public / private / administrators only), asking to join
 * public groups, withdrawing, approving and rejecting, hidden group names in replies.
 * (was verify/request_check.js, step 08b; unchanged checks, own test names)
 */
const GROUPS = ['zz-r-pub', 'zz-r-pub2', 'zz-r-priv', 'zz-r-adm', 'zz-r-x', 'zz-r-def', 'zz-r-bad'];
const USERS = ['zz_r_req', 'zz_r_other', 'zz_r_boss', 'zz_r_tmp'];
const TITLES = ['zz_r_pub', 'zz_r_mixed'];

async function run(t) {
	const { check, enc } = t;
	const ADMIN = t.config.admin;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const myGroups = tok => call('GET', '/api/me/groups', tok);
	const ask = (tok, group, message) => call('POST', '/api/me/group-requests', tok, message === undefined ? { group } : { group, message });
	const withdraw = (tok, id) => call('DELETE', '/api/me/group-requests/' + enc(id), tok);
	const decide = (tok, id, action, reason) => call('PUT', '/api/admin/group-requests/' + enc(id), tok, { action, reason });
	const entry = (r, name) => r.data && r.data.groups && r.data.groups.find(g => g.name === name);

	const admin = await t.adminLogin();
	const clean = async () => {
		for (const x of TITLES) await call('DELETE', '/api/tiddlers/' + enc(x), admin);
		await call('PUT', '/api/admin/users/zz_r_boss', admin, { groups: [] });
		for (const u of USERS) await call('DELETE', '/api/admin/users/' + u, admin);
		for (const g of GROUPS) await call('DELETE', '/api/admin/groups/' + g + '?force=true', admin);
	};
	t.onCleanup(clean);
	await clean();

	// ---- groups with a visibility ----
	let r = await call('POST', '/api/admin/groups', admin, { name: 'zz-r-def', description: 'no visibility given' });
	check('new group without visibility -> private', r.status === 200 && r.data.group.visibility === 'private', r.json);
	r = await call('POST', '/api/admin/groups', admin, { name: 'zz-r-bad', visibility: 'secret' });
	check('unknown visibility -> 400', r.status === 400, r.json);
	await call('POST', '/api/admin/groups', admin, { name: 'zz-r-pub', description: 'Open group', visibility: 'public' });
	await call('POST', '/api/admin/groups', admin, { name: 'zz-r-pub2', visibility: 'public' });
	await call('POST', '/api/admin/groups', admin, { name: 'zz-r-priv', description: 'Secret project', visibility: 'private' });
	await call('POST', '/api/admin/groups', admin, { name: 'zz-r-x', visibility: 'private' });
	r = await call('POST', '/api/admin/groups', admin, { name: 'zz-r-adm', visibility: 'admin' });
	check('administrators-only group created', r.status === 200 && r.data.group.visibility === 'admin', r.json);
	r = await call('GET', '/api/admin/groups', admin);
	const gp = r.data && r.data.find(g => g.name === 'zz-r-pub');
	check('admin group list has visibility and pendingRequests', !!gp && gp.visibility === 'public' && gp.pendingRequests === 0, gp);

	// ---- administrators-only groups: administrators only ----
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_r_tmp', password: 'tmp-pass-123', groups: ['zz-r-adm'] });
	check('normal user created IN an admin-only group -> 400', r.status === 400 && /Only administrators/.test(r.msg), r.json);
	await call('POST', '/api/admin/users', admin, { username: 'zz_r_req', password: 'req-pass-123', groups: ['zz-r-priv'] });
	await call('POST', '/api/admin/users', admin, { username: 'zz_r_other', password: 'other-pass-1', groups: ['zz-r-x'] });
	r = await call('PUT', '/api/admin/users/zz_r_other', admin, { groups: ['zz-r-x', 'zz-r-adm'] });
	check('admin-only group given to a normal user -> 400', r.status === 400, r.json);
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_r_boss', password: 'boss-pass-123', groups: ['zz-r-adm'], isAdmin: true });
	check('administrator CAN be in an admin-only group', r.status === 200, r.json);
	r = await call('PUT', '/api/admin/users/zz_r_boss', admin, { isAdmin: false });
	check('demoting a member of an admin-only group -> 400 "remove first"', r.status === 400 && /Remove "zz_r_boss"/.test(r.msg), r.json);
	r = await call('PUT', '/api/admin/groups/zz-r-priv', admin, { visibility: 'admin' });
	check('group with normal members cannot become admin-only (409, names them)', r.status === 409 && /zz_r_req/.test(r.msg), r.json);

	const req = await t.login('zz_r_req', 'req-pass-123');
	const other = await t.login('zz_r_other', 'other-pass-1');
	check('test users can log in', !!(req && other));

	// ---- what users see ----
	r = await myGroups(req);
	check('GET /api/me/groups works for a user', r.status === 200 && Array.isArray(r.data.groups), r.json);
	check('...public group listed, can request', !!entry(r, 'zz-r-pub') && entry(r, 'zz-r-pub').canRequest === true && entry(r, 'zz-r-pub').description === 'Open group');
	check('...own PRIVATE group listed as member', !!entry(r, 'zz-r-priv') && entry(r, 'zz-r-priv').member === true && entry(r, 'zz-r-priv').canRequest === false);
	check('...admin-only group NOT listed', !entry(r, 'zz-r-adm'));
	check('...private group of others NOT listed', !entry(r, 'zz-r-x'));
	r = await myGroups(other);
	check('other user does not see zz-r-priv', !entry(r, 'zz-r-priv') && !!entry(r, 'zz-r-pub'));
	r = await myGroups(admin);
	check('administrator sees every group, cannot request', !!entry(r, 'zz-r-adm') && !!entry(r, 'zz-r-x') && r.data.groups.every(g => g.canRequest === false));

	// ---- asking to join ----
	r = await ask(other, 'zz-r-priv');
	check('ask for a PRIVATE group -> 404 (not revealed)', r.status === 404 && r.msg === 'No such group', r.json);
	r = await ask(other, 'zz-r-adm');
	check('ask for an ADMIN-ONLY group -> 404', r.status === 404 && r.msg === 'No such group', r.json);
	r = await ask(other, 'zz-r-nothing');
	check('ask for a missing group -> same 404', r.status === 404 && r.msg === 'No such group', r.json);
	r = await ask(req, 'zz-r-priv');
	check('ask for a group I am in -> 409', r.status === 409, r.json);
	r = await ask(admin, 'zz-r-pub');
	check('administrator asking -> 400', r.status === 400, r.json);
	r = await ask(req, 'zz-r-pub', 'x'.repeat(501));
	check('message over 500 characters -> 400', r.status === 400, r.json);
	r = await ask(req, 'zz-r-pub', 'Joining the payroll project <b>now</b>');
	check('ask to join a public group with a message -> pending', r.status === 200 && r.data.request.status === 'pending' && r.data.request.message === 'Joining the payroll project <b>now</b>', r.json);
	const reqId = r.data && r.data.request.id;
	r = await ask(req, 'ZZ-R-PUB');
	check('asking again (any case) -> 409', r.status === 409, r.json);
	r = await myGroups(req);
	check('my groups shows the pending request, no second request possible', entry(r, 'zz-r-pub').pending && entry(r, 'zz-r-pub').pending.id === reqId && entry(r, 'zz-r-pub').canRequest === false && r.data.pendingCount === 1, entry(r, 'zz-r-pub'));
	r = await call('GET', '/api/admin/groups', admin);
	check('admin group list counts 1 open request', r.data.find(g => g.name === 'zz-r-pub').pendingRequests === 1);

	// ---- withdrawing ----
	r = await ask(other, 'zz-r-pub');
	const otherId = r.data && r.data.request.id;
	r = await withdraw(req, otherId);
	check('withdrawing someone else\'s request -> 404', r.status === 404, r.json);
	r = await withdraw(other, otherId);
	check('withdrawing my own request -> cancelled', r.status === 200 && r.data.request.status === 'cancelled', r.json);
	r = await withdraw(other, otherId);
	check('withdrawing twice -> 409', r.status === 409, r.json);
	r = await myGroups(other);
	check('after withdrawing I can ask again', entry(r, 'zz-r-pub').canRequest === true && entry(r, 'zz-r-pub').pending === null);

	// ---- administrator's list ----
	r = await call('GET', '/api/admin/group-requests?status=pending', admin);
	check('admin: pending list has the open request only', r.status === 200 && r.data.some(x => x.id === reqId) && !r.data.some(x => x.id === otherId), r.data);
	r = await call('GET', '/api/admin/group-requests', admin);
	check('admin: full list also has the withdrawn one', r.data.some(x => x.id === otherId && x.status === 'cancelled'));
	r = await call('GET', '/api/admin/group-requests', req);
	check('normal user cannot list requests (403)', r.status === 403, r.json);
	r = await decide(req, reqId, 'approve');
	check('normal user cannot approve (403)', r.status === 403, r.json);
	r = await decide(admin, reqId, 'maybe');
	check('unknown action -> 400', r.status === 400, r.json);

	// ---- approving ----
	await call('PUT', '/api/tiddlers/zz_r_pub', admin, { text: 'for zz-r-pub', groups: ['zz-r-pub'] });
	r = await call('GET', '/api/tiddlers/zz_r_pub', req);
	check('before approval: tiddler of zz-r-pub not visible (404)', r.status === 404, r.json);
	r = await decide(admin, reqId, 'approve');
	check('approve -> approved, decidedBy admin', r.status === 200 && r.data.request.status === 'approved' && r.data.request.decidedBy === ADMIN, r.json);
	r = await call('GET', '/api/me', req);
	check('the user is now in zz-r-pub (same login, no new login needed)', r.data.groups.indexOf('zz-r-pub') !== -1, r.data);
	r = await call('GET', '/api/tiddlers/zz_r_pub', req);
	check('...and can open its tiddlers', r.status === 200, r.json);
	r = await myGroups(req);
	check('my groups: zz-r-pub now member', entry(r, 'zz-r-pub').member === true && entry(r, 'zz-r-pub').pending === null);
	r = await decide(admin, reqId, 'reject');
	check('deciding twice -> 409', r.status === 409, r.json);

	// ---- rejecting ----
	r = await ask(other, 'zz-r-pub', 'please');
	const rejectId = r.data && r.data.request.id;
	r = await decide(admin, rejectId, 'reject', 'Not in this project');
	check('reject with a reason', r.status === 200 && r.data.request.status === 'rejected' && r.data.request.reason === 'Not in this project', r.json);
	r = await call('GET', '/api/me', other);
	check('rejected user did not get the group', r.data.groups.indexOf('zz-r-pub') === -1);
	r = await ask(other, 'zz-r-pub');
	check('after a rejection the user may ask again', r.status === 200, r.json);

	// ---- a public group becomes private: open requests are closed ----
	r = await call('PUT', '/api/admin/groups/zz-r-pub', admin, { visibility: 'private' });
	check('public -> private closes 1 open request', r.status === 200 && r.data.closedRequests === 1 && r.data.group.visibility === 'private', r.json);
	r = await call('GET', '/api/admin/group-requests', admin);
	const closed = r.data.find(x => x.username === 'zz_r_other' && x.group === 'zz-r-pub' && x.status === 'rejected' && /no longer open/.test(x.reason));
	check('...the request is rejected with a reason', !!closed);
	r = await myGroups(other);
	check('...and zz-r-pub disappears from the other user\'s list', !entry(r, 'zz-r-pub'));
	r = await call('PUT', '/api/admin/groups/zz-r-pub', admin, {});
	check('update with nothing to change -> 400', r.status === 400, r.json);

	// ---- hidden group names in tiddler replies ----
	await call('PUT', '/api/tiddlers/zz_r_mixed', admin, { text: 'mixed', groups: ['zz-r-x', 'zz-r-pub2', 'zz-r-priv', 'zz-r-adm'] });
	r = await call('GET', '/api/tiddlers/zz_r_mixed', other);
	check('member of zz-x sees only zz-x and public zz-r-pub2 (not private zz-r-priv, not zz-r-adm)', r.status === 200 && r.data.groups.join() === 'zz-r-x,zz-r-pub2', r.data && r.data.groups);
	r = await call('GET', '/api/tiddlers', other);
	const listed = r.data && r.data.find(t => t.title === 'zz_r_mixed');
	check('...same in the list', !!listed && listed.groups.join() === 'zz-r-x,zz-r-pub2', listed);
	r = await call('GET', '/api/me/access', other);
	const acc = r.data && r.data.accessible.find(t => t.title === 'zz_r_mixed');
	check('...same in My access', !!acc && acc.groups.join() === 'zz-r-x,zz-r-pub2', acc);
	r = await call('GET', '/api/tiddlers/zz_r_mixed', req);
	check('member of zz-r-priv sees zz-r-pub2 and zz-r-priv (not zz-r-x, not zz-r-adm)', r.status === 200 && r.data.groups.join() === 'zz-r-pub2,zz-r-priv', r.data && r.data.groups);
	r = await call('GET', '/api/tiddlers/zz_r_mixed', admin);
	check('administrator sees all 4 groups', r.data.groups.length === 4, r.data.groups);
	r = await call('PUT', '/api/tiddlers/zz_r_mixed', other, { text: 'edited by other' });
	check('a member\'s save keeps ALL groups in the file', r.status === 200 && r.data.tiddler.groups.join() === 'zz-r-x,zz-r-pub2', r.json);
	r = await call('GET', '/api/admin/tiddlers', admin);
	check('...admin list still shows the 4 groups', r.data.find(t => t.title === 'zz_r_mixed').groups.length === 4);

	// ---- deleting removes requests ----
	r = await ask(other, 'zz-r-pub2');
	await call('DELETE', '/api/admin/groups/zz-r-pub2?force=true', admin);
	r = await call('GET', '/api/admin/group-requests', admin);
	check('deleting a group removes its requests', !r.data.some(x => x.group === 'zz-r-pub2'));
	await call('DELETE', '/api/admin/users/zz_r_other', admin);
	r = await call('GET', '/api/admin/group-requests', admin);
	check('deleting a user removes their requests', !r.data.some(x => x.username === 'zz_r_other'));
}

module.exports = { name: 'requests', modes: ['users'], description: 'group visibility, join requests, approval, hidden group names', run };
