/**
 * admin - the admin API: groups, users, passwords, disabling, administrators and the
 * "at least one administrator" rules, tiddler groups in bulk, deleting groups/users.
 * (was verify/admin_check.js, step 07; unchanged checks, own test names)
 *
 * The configured administrator is demoted once by a second test administrator and
 * restored right after (also when the suite stops half-way).
 */
const GROUPS = ['zz-a-red', 'zz-a-blue'];
const USERS = ['zz_a_ann', 'zz_a_x', 'zz_a_admin2'];
const TITLES = ['zz_a_one', 'zz_a_two', 'zz_a_three'];

async function run(t) {
	const { check, enc } = t;
	const ADMIN = t.config.admin;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const names = r => (Array.isArray(r.data) ? r.data.map(x => x.username || x.name || x.title) : []);
	let admin2;
	let demoted = false;

	let admin = await t.adminLogin();
	const clean = async () => {
		if (demoted && admin2) await call('PUT', '/api/admin/users/' + ADMIN, admin2, { isAdmin: true });
		demoted = false;
		admin = await t.login(ADMIN, t.config.password) || admin;
		for (const x of TITLES) await call('DELETE', '/api/tiddlers/' + enc(x), admin);
		for (const u of USERS) await call('DELETE', '/api/admin/users/' + u, admin);
		for (const g of GROUPS) await call('DELETE', '/api/admin/groups/' + g + '?force=true', admin);
	};
	t.onCleanup(clean);
	await clean();


	// ================= groups =================
	let r = await call('POST', '/api/admin/groups', admin, { name: 'ZZ-A-Red', description: 'test group red' });
	check('create group (name stored in lower case)', r.status === 200 && r.data.group.name === 'zz-a-red', r.json);
	await call('POST', '/api/admin/groups', admin, { name: 'zz-a-blue' });
	r = await call('POST', '/api/admin/groups', admin, { name: 'zz-a-red' });
	check('create duplicate group: 409', r.status === 409, r.json);
	r = await call('POST', '/api/admin/groups', admin, { name: 'bad name!' });
	check('create group with invalid name: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/admin/groups/zz-a-red', admin, { description: 'red team' });
	check('update group description', r.status === 200 && r.data.group.description === 'red team', r.json);
	r = await call('GET', '/api/admin/groups', admin);
	const red = r.data && r.data.find(g => g.name === 'zz-a-red');
	check('list groups: has counts (0 users, 0 tiddlers)', !!red && red.users === 0 && red.tiddlers === 0, red);

	// ================= users =================
	r = await call('POST', '/api/admin/users', admin, { username: 'ZZ_A_Ann', password: 'ann-pass-12', groups: ['zz-a-red'] });
	check('create user (lower-cased, default group = first group)', r.status === 200 && r.data.user.username === 'zz_a_ann' &&
		r.data.user.defaultGroup === 'zz-a-red', r.json);
	check('reply never contains a password hash', r.text.indexOf('pbkdf2') === -1 && r.text.indexOf('passwordHash') === -1);
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_a_ann', password: 'ann-pass-12' });
	check('create duplicate user: 409', r.status === 409, r.json);
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_a_x', password: 'short' });
	check('create user with short password: 400', r.status === 400, r.json);
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_a_x', password: 'long-enough-1', groups: ['zz-a-nope'] });
	check('create user in an unknown group: 400 "Unknown group"', r.status === 400 && /Unknown group/.test(r.msg), r.json);
	r = await call('POST', '/api/admin/users', admin, { username: 'zz_a_x', password: 'long-enough-1', groups: ['zz-a-red'], defaultGroup: 'zz-a-blue' });
	check('default group not among the groups: 400', r.status === 400, r.json);
	r = await call('GET', '/api/admin/users', admin);
	check('list users: contains zz_a_ann, no hashes', names(r).indexOf('zz_a_ann') !== -1 && r.text.indexOf('pbkdf2') === -1, names(r));

	let ann = await t.login('zz_a_ann', 'ann-pass-12');
	check('new user can log in', !!ann);
	r = await call('GET', '/api/admin/users', ann);
	check('normal user on the admin API: 403 "Administrator only"', r.status === 403 && r.msg === 'Administrator only', r.json);
	r = await call('GET', '/api/admin/users');
	check('no login on the admin API: 401', r.status === 401, r.json);

	r = await call('PUT', '/api/admin/users/zz_a_ann', admin, { groups: ['zz-a-red', 'zz-a-blue'], defaultGroup: 'zz-a-blue' });
	check('update groups + default group', r.status === 200 && r.data.user.groups.join() === 'zz-a-red,zz-a-blue' && r.data.user.defaultGroup === 'zz-a-blue', r.json);
	r = await call('GET', '/api/me', ann);
	check('...user sees the new groups at once (same login)', r.data && r.data.groups.join() === 'zz-a-red,zz-a-blue', r.data);
	r = await call('PUT', '/api/admin/users/zz_a_ann', admin, { groups: ['zz-a-red'] });
	check('removing the default group picks another default', r.status === 200 && r.data.user.defaultGroup === 'zz-a-red', r.json);

	r = await call('PUT', '/api/admin/users/zz_a_ann', admin, { password: 'ann-pass-new' });
	check('reset password: 200', r.status === 200, r.json);
	r = await call('GET', '/api/me', ann);
	check('...the user\'s old login is ended (401)', r.status === 401, r.json);
	check('...old password no longer works', !(await t.login('zz_a_ann', 'ann-pass-12')));
	ann = await t.login('zz_a_ann', 'ann-pass-new');
	check('...new password works', !!ann);

	r = await call('PUT', '/api/admin/users/zz_a_ann', admin, { disabled: true });
	check('disable user', r.status === 200 && r.data.user.disabled === true, r.json);
	r = await call('GET', '/api/me', ann);
	check('...disabled user\'s login ends at once (401)', r.status === 401, r.json);
	r = await call('POST', '/api/login', null, { username: 'zz_a_ann', password: 'ann-pass-new' });
	check('...and cannot log in (403)', r.status === 403, r.json);
	r = await call('PUT', '/api/admin/users/zz_a_ann', admin, { disabled: false });
	ann = await t.login('zz_a_ann', 'ann-pass-new');
	check('enable user: can log in again', r.status === 200 && !!ann, r.json);
	r = await call('PUT', '/api/admin/users/zz_a_nobody', admin, { disabled: true });
	check('update unknown user: 404', r.status === 404, r.json);

	// ================= self-protection and administrators =================
	r = await call('PUT', '/api/admin/users/' + ADMIN, admin, { isAdmin: false });
	check('admin removing OWN admin rights: 400', r.status === 400 && /own administrator/.test(r.msg), r.json);
	r = await call('PUT', '/api/admin/users/' + ADMIN, admin, { disabled: true });
	check('admin disabling OWN account: 400', r.status === 400, r.json);
	r = await call('DELETE', '/api/admin/users/' + ADMIN, admin);
	check('admin deleting OWN account: 400', r.status === 400, r.json);

	r = await call('POST', '/api/admin/users', admin, { username: 'zz_a_admin2', password: 'admin2-pass-1', isAdmin: true });
	check('create a second administrator', r.status === 200 && r.data.user.isAdmin === true, r.json);
	admin2 = await t.login('zz_a_admin2', 'admin2-pass-1');
	r = await call('GET', '/api/admin/groups', admin2);
	check('...second administrator can use the admin API', r.status === 200, r.json);

	r = await call('PUT', '/api/admin/users/' + ADMIN, admin2, { isAdmin: false });
	demoted = r.status === 200;
	check('another admin can remove ' + ADMIN + '\'s admin rights', demoted, r.json);
	r = await call('GET', '/api/admin/users', admin);
	check('...' + ADMIN + ' loses admin access at once (403, same login)', r.status === 403, r.json);
	r = await call('DELETE', '/api/admin/users/zz_a_admin2', admin2);
	check('last remaining admin cannot delete themselves: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/admin/users/' + ADMIN, admin2, { isAdmin: true });
	demoted = !(r.status === 200);
	check('restore ' + ADMIN + ' as administrator', r.status === 200 && r.data.user.isAdmin === true, r.json);
	r = await call('GET', '/api/admin/users', admin);
	check('...' + ADMIN + ' has admin access again', r.status === 200, r.json);

	// ================= tiddler groups =================
	for (const t of ['zz_a_one', 'zz_a_two', 'zz_a_three']) {
		await call('PUT', '/api/tiddlers/' + enc(t), admin, { text: 'zzadminword ' + t, groups: [] });
	}
	r = await call('GET', '/api/admin/tiddlers?ungrouped=true', admin);
	check('list ungrouped tiddlers: includes the 3 new ones', ['zz_a_one', 'zz_a_two', 'zz_a_three'].every(t => names(r).indexOf(t) !== -1), names(r));
	r = await call('GET', '/api/tiddlers', ann);
	// tiddlers without a group: administrators only (UNGROUPED_POLICY=admin) or everyone
	const everyone = t.health.ungroupedPolicy === 'everyone';
	const annSees = () => names(r).filter(x => x.startsWith('zz_a_')).sort().join();
	check('zz_a_ann (zz-a-red) sees ' + (everyone ? 'all 3 (policy everyone)' : 'none of them yet (admin-only)'),
		annSees() === (everyone ? 'zz_a_one,zz_a_three,zz_a_two' : ''), names(r));

	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_a_one', 'zz_a_two', 'zz_a_missing'], groups: ['zz-a-red'], mode: 'set' });
	check('bulk set [zz-a-red] on 2 tiddlers, 1 not found reported', r.status === 200 && r.data.updated.length === 2 &&
		r.data.notFound.join() === 'zz_a_missing', r.json);
	r = await call('GET', '/api/tiddlers', ann);
	check('...zz_a_ann now sees zz_a_one and zz_a_two' + (everyone ? ' (and zz_a_three, no group)' : ''),
		annSees() === (everyone ? 'zz_a_one,zz_a_three,zz_a_two' : 'zz_a_one,zz_a_two'), names(r));
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_a_one'], groups: ['zz-a-blue'], mode: 'add' });
	check('add a group: [zz-a-red, zz-a-blue]', r.data && r.data.updated[0].groups.join() === 'zz-a-red,zz-a-blue', r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_a_one'], groups: ['zz-a-red'], mode: 'remove' });
	check('remove a group: [zz-a-blue]', r.data && r.data.updated[0].groups.join() === 'zz-a-blue', r.json);
	r = await call('GET', '/api/tiddlers/zz_a_one', ann);
	check('...zz_a_ann (zz-a-red only) can no longer open zz_a_one (404)', r.status === 404, r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_a_one'], groups: ['zz-a-nope'] });
	check('unknown group: 400', r.status === 400 && /Unknown group/.test(r.msg), r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_a_one'], groups: ['zz-a-red'], mode: 'swap' });
	check('bad mode: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: [], groups: ['zz-a-red'] });
	check('no titles: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', ann, { titles: ['zz_a_two'], groups: ['zz-a-blue'] });
	check('normal user cannot change tiddler groups: 403', r.status === 403, r.json);

	// ================= deleting groups =================
	r = await call('GET', '/api/admin/groups', admin);
	const red2 = r.data.find(g => g.name === 'zz-a-red');
	check('group counts: zz-a-red used by 1 user and 1 tiddler', red2.users === 1 && red2.tiddlers === 1, red2);
	r = await call('DELETE', '/api/admin/groups/zz-a-red', admin);
	check('delete group in use (no force): 409 with counts', r.status === 409 && /1 user\(s\) and 1 tiddler\(s\)/.test(r.msg), r.json);
	r = await call('DELETE', '/api/admin/groups/zz-a-red?force=true', admin);
	check('delete with force: removed from 1 user and 1 tiddler', r.status === 200 && r.data.removedFromUsers === 1 && r.data.removedFromTiddlers === 1, r.json);
	r = await call('GET', '/api/me', ann);
	check('...zz_a_ann has no groups now', r.data && r.data.groups.length === 0 && r.data.defaultGroup === null, r.data);
	r = await call('GET', '/api/admin/tiddlers?ungrouped=true', admin);
	check('...zz_a_two has no group now (admin-only)', names(r).indexOf('zz_a_two') !== -1, names(r));
	r = await call('DELETE', '/api/admin/groups/zz-a-blue?force=true', admin);
	check('delete second group', r.status === 200, r.json);
	r = await call('DELETE', '/api/admin/groups/zz-a-blue', admin);
	check('delete unknown group: 404', r.status === 404, r.json);

	// ================= deleting users =================
	r = await call('DELETE', '/api/admin/users/zz_a_ann', admin);
	check('delete user', r.status === 200 && r.data.deleted === 'zz_a_ann', r.json);
	r = await call('GET', '/api/me', ann);
	check('...their login ends at once (401)', r.status === 401, r.json);
	check('...and they cannot log in', !(await t.login('zz_a_ann', 'ann-pass-new')));
	r = await call('DELETE', '/api/admin/users/zz_a_admin2', admin);
	check('delete the second administrator', r.status === 200, r.json);
}

module.exports = { name: 'admin', modes: ['users'], description: 'admin API: users, groups, admin rules, bulk tiddler groups', run };
