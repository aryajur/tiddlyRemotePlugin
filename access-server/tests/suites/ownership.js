/**
 * ownership - the owner of a tiddler, choosing and changing groups, who may delete,
 * tiddlers without an owner, and "My access".
 * (was verify/owner_check.js, steps 07b/08b; unchanged checks, own test names)
 */
const GROUPS = ['zz-o-red', 'zz-o-blue', 'zz-o-green'];
const USERS = ['zz_o_owner', 'zz_o_mate', 'zz_o_other'];
const TITLES = ['zz_o_blue', 'zz_o_default', 'zz_o_noowner', 'zz_o_mates', 'zz_o_fake', 'zz_o_both'];

async function run(t) {
	const { check, enc } = t;
	const ADMIN = t.config.admin;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const put = (tok, x, body) => call('PUT', '/api/tiddlers/' + enc(x), tok, body);
	const get = (tok, x) => call('GET', '/api/tiddlers/' + enc(x), tok);
	const del = (tok, x) => call('DELETE', '/api/tiddlers/' + enc(x), tok);
	const myGroups = (tok, title, groups) => call('PUT', '/api/me/tiddler-groups', tok, { title, groups });

	const admin = await t.adminLogin();
	const clean = async () => {
		for (const x of TITLES) await del(admin, x);
		for (const u of USERS) await call('DELETE', '/api/admin/users/' + u, admin);
		for (const g of GROUPS) await call('DELETE', '/api/admin/groups/' + g + '?force=true', admin);
	};
	t.onCleanup(clean);
	await clean();

	// ---- setup through the admin API ----
	// public: since step 08b a user only SEES group names that are public or their own
	for (const g of ['zz-o-red', 'zz-o-blue', 'zz-o-green']) await call('POST', '/api/admin/groups', admin, { name: g, visibility: 'public' });
	await call('POST', '/api/admin/users', admin, { username: 'zz_o_owner', password: 'owner-pass-1', groups: ['zz-o-red', 'zz-o-blue'], defaultGroup: 'zz-o-red' });
	await call('POST', '/api/admin/users', admin, { username: 'zz_o_mate', password: 'mate-pass-12', groups: ['zz-o-red'] });
	await call('POST', '/api/admin/users', admin, { username: 'zz_o_other', password: 'other-pass-1', groups: ['zz-o-blue'] });
	const owner = await t.login('zz_o_owner', 'owner-pass-1');
	const mate = await t.login('zz_o_mate', 'mate-pass-12');
	const other = await t.login('zz_o_other', 'other-pass-1');
	check('test users can log in', !!(owner && mate && other));

	// ---- choosing groups when creating ----
	let r = await put(owner, 'zz_o_blue', { text: 'chosen blue', groups: ['zz-o-blue'] });
	check('user in 2 groups CHOOSES [zz-o-blue] when saving', r.status === 200 && r.data.tiddler.groups.join() === 'zz-o-blue', r.json);
	check('...the server records the owner', r.data && r.data.tiddler.owner === 'zz_o_owner', r.data && r.data.tiddler);
	r = await put(owner, 'zz_o_default', { text: 'no choice' });
	check('no choice -> default group [zz-o-red]', r.status === 200 && r.data.tiddler.groups.join() === 'zz-o-red', r.json);
	r = await put(owner, 'zz_o_both', { text: 'both', groups: ['zz-o-red', 'zz-o-blue'] });
	check('choose BOTH own groups', r.status === 200 && r.data.tiddler.groups.join() === 'zz-o-red,zz-o-blue', r.json);
	await del(owner, 'zz_o_both');
	r = await put(mate, 'zz_o_fake', { text: 'x', owner: 'zz_o_owner' });
	check('"owner" in a request is ignored: creator becomes owner', r.status === 200 && r.data.tiddler.owner === 'zz_o_mate', r.json);

	// ---- owner visible in replies ----
	r = await get(mate, 'zz_o_default');
	check('GET shows owner and groups', r.status === 200 && r.data.owner === 'zz_o_owner' && r.data.groups.join() === 'zz-o-red', r.data);
	r = await call('GET', '/api/tiddlers', mate);
	const entry = r.data && r.data.find(t => t.title === 'zz_o_default');
	check('list shows owner', !!entry && entry.owner === 'zz_o_owner', entry);

	// ---- group member (not owner) ----
	r = await put(mate, 'zz_o_default', { text: 'edited by mate' });
	check('member edits text: 200', r.status === 200, r.json);
	r = await get(admin, 'zz_o_default');
	check('...owner stays zz_o_owner after a member edit', r.data && r.data.owner === 'zz_o_owner' && r.data.text === 'edited by mate', r.data);
	r = await put(mate, 'zz_o_default', { text: 'x', owner: 'zz_o_mate' });
	r = await get(admin, 'zz_o_default');
	check('member cannot take ownership via "owner" in the request', r.data && r.data.owner === 'zz_o_owner', r.data);
	r = await put(mate, 'zz_o_default', { text: 'x', groups: ['zz-o-red'] });
	check('member re-sending the SAME groups: allowed (200)', r.status === 200, r.json);
	r = await put(mate, 'zz_o_default', { text: 'x', groups: [] });
	check('member changing groups via PUT: 403', r.status === 403 && /owner or an administrator/.test(r.msg), r.json);
	r = await myGroups(mate, 'zz_o_default', ['zz-o-red']);
	check('member changing groups via /api/me/tiddler-groups: 403', r.status === 403, r.json);
	r = await del(mate, 'zz_o_default');
	check('member deleting: 403 "Only the owner (\\"zz_o_owner\\") or an administrator"', r.status === 403 && /zz_o_owner/.test(r.msg), r.json);
	r = await get(admin, 'zz_o_default');
	check('...still exists', r.status === 200);

	// ---- outsider ----
	r = await del(other, 'zz_o_default');
	check('outsider (no shared group) deleting: 404 (it does not exist for them)', r.status === 404, r.json);
	r = await myGroups(other, 'zz_o_default', ['zz-o-blue']);
	check('outsider changing its groups: 404', r.status === 404, r.json);

	// ---- owner changes groups ----
	r = await myGroups(owner, 'zz_o_default', ['zz-o-red', 'zz-o-blue']);
	check('owner changes groups to [zz-o-red, zz-o-blue]', r.status === 200 && r.data.groups.join() === 'zz-o-red,zz-o-blue', r.json);
	r = await get(other, 'zz_o_default');
	check('...zz_o_other (zz-o-blue) can now open it', r.status === 200, r.json);
	r = await myGroups(owner, 'zz_o_default', ['zz-o-green']);
	check('owner choosing a group they are NOT in: 400', r.status === 400 && /member of/.test(r.msg), r.json);
	r = await myGroups(owner, 'zz_o_default', []);
	check('owner removing all groups: 400 "Choose at least one group"', r.status === 400 && /at least one/.test(r.msg), r.json);
	r = await put(owner, 'zz_o_default', { text: 'owner edit', groups: ['zz-o-red'] });
	check('owner changes groups via PUT too: [zz-o-red]', r.status === 200 && r.data.tiddler.groups.join() === 'zz-o-red', r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: ['zz_o_default'], groups: ['zz-o-green'], mode: 'add' });
	r = await myGroups(owner, 'zz_o_default', ['zz-o-blue']);
	check('admin-added group the owner is not in is KEPT: [zz-o-blue, zz-o-green]', r.status === 200 && r.data.groups.join() === 'zz-o-blue,zz-o-green', r.json);

	// ---- admin ----
	r = await myGroups(admin, 'zz_o_default', ['zz-o-red']);
	check('admin can change groups of any tiddler (exactly as asked)', r.status === 200 && r.data.groups.join() === 'zz-o-red', r.json);
	r = await myGroups(admin, 'zz_o_default', ['zz-o-nope']);
	check('admin: unknown group refused (400)', r.status === 400 && /Unknown group/.test(r.msg), r.json);

	// ---- tiddlers without an owner ----
	await put(admin, 'zz_o_noowner', { text: 'legacy', groups: ['zz-o-red'] });
	r = await call('PUT', '/api/admin/tiddler-owner', admin, { titles: ['zz_o_noowner', 'zz_o_missing'], owner: null });
	check('admin removes owner (simulates an older tiddler); not-found reported', r.status === 200 && r.data.updated.length === 1 && r.data.notFound.join() === 'zz_o_missing', r.json);
	r = await del(mate, 'zz_o_noowner');
	check('no owner: member cannot delete (403 "Only an administrator ... no owner")', r.status === 403 && /no owner/.test(r.msg), r.json);
	r = await myGroups(mate, 'zz_o_noowner', ['zz-o-red']);
	check('no owner: member cannot change groups (403)', r.status === 403, r.json);
	r = await call('PUT', '/api/admin/tiddler-owner', admin, { titles: ['zz_o_noowner'], owner: 'zz_o_nobody' });
	check('admin: owner must be an existing user (400)', r.status === 400, r.json);
	r = await call('PUT', '/api/admin/tiddler-owner', admin, { titles: ['zz_o_noowner'], owner: 'ZZ_O_Mate' });
	check('admin gives it an owner (zz_o_mate)', r.status === 200 && r.data.updated[0].owner === 'zz_o_mate', r.json);
	r = await call('GET', '/api/admin/tiddlers', admin);
	const legacy = r.data && r.data.find(t => t.title === 'zz_o_noowner');
	check('admin tiddler list shows the owner', !!legacy && legacy.owner === 'zz_o_mate', legacy);
	r = await call('PUT', '/api/admin/tiddler-owner', mate, { titles: ['zz_o_noowner'], owner: 'zz_o_mate' });
	check('normal user cannot set owners (403)', r.status === 403, r.json);
	r = await del(mate, 'zz_o_noowner');
	check('...now its owner zz_o_mate can delete it', r.status === 200, r.json);

	// ---- My access ----
	r = await call('GET', '/api/me/access', owner);
	const ownedTitles = r.data ? r.data.owned.map(t => t.title).filter(t => t.startsWith('zz_o_')).sort() : [];
	check('my access (owner): groups, default group', r.status === 200 && r.data.groups.join() === 'zz-o-red,zz-o-blue' && r.data.defaultGroup === 'zz-o-red', r.data && { groups: r.data.groups, def: r.data.defaultGroup });
	check('my access (owner): owned = zz_o_blue, zz_o_default', ownedTitles.join() === 'zz_o_blue,zz_o_default', ownedTitles);
	r = await call('GET', '/api/me/access', mate);
	const mateOwned = r.data.owned.map(t => t.title).filter(t => t.startsWith('zz_o_'));
	const mateSees = r.data.accessible.map(t => t.title).filter(t => t.startsWith('zz_o_')).sort();
	check('my access (member): owns only zz_o_fake', mateOwned.join() === 'zz_o_fake', mateOwned);
	check('my access (member): can access zz_o_default + zz_o_fake, not the blue one', mateSees.join() === 'zz_o_default,zz_o_fake', mateSees);
	const def = r.data.accessible.find(t => t.title === 'zz_o_default');
	check('my access: each accessible tiddler shows groups and owner', !!def && def.owner === 'zz_o_owner' && def.groups.join() === 'zz-o-red', def);
	check('my access: counts match the lists', r.data.counts.owned === r.data.owned.length && r.data.counts.accessible === r.data.accessible.length, r.data.counts);
	r = await call('GET', '/api/me/access', admin);
	check('my access (admin): can access every test tiddler', ['zz_o_blue', 'zz_o_default', 'zz_o_fake'].every(t => r.data.accessible.some(x => x.title === t)));
	r = await call('GET', '/api/me/access');
	check('my access without login: 401', r.status === 401, r.json);

	// ---- owner deletes ----
	r = await del(owner, 'zz_o_blue');
	check('owner deletes own tiddler: 200', r.status === 200, r.json);
	r = await del(admin, 'zz_o_default');
	check('admin deletes someone else\'s tiddler: 200', r.status === 200, r.json);
}

module.exports = { name: 'ownership', modes: ['users'], description: 'owner, choosing/changing groups, delete rights, My access', run };
