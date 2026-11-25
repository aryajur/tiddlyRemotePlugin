/**
 * groups - who can list, search, open, edit, create and delete which tiddlers.
 * (was verify/group_check.js, steps 06/07b; test users are now made through the admin API)
 *
 * Works with both UNGROUPED_POLICY values (read from /health).
 */
const HR = 'zz-g-hr', ENG = 'zz-g-eng';
const USERS = ['zz_g_hr', 'zz_g_eng', 'zz_g_both', 'zz_g_none'];
const TITLES = ['zz_g_hr', 'zz_g_eng', 'zz_g_both', 'zz_g_none', 'zz_g_new_hr', 'zz_g_new_both', 'zz_g_new_both2',
	'zz_g_new_hr2', 'zz_g_new_none', 'zz_g_admin_default', 'zz_g_x/y', 'zz_g_x_y'];

async function run(t) {
	const { check, enc } = t;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const list = r => (Array.isArray(r.data) ? r.data.map(x => x.title).filter(x => x.startsWith('zz_g_')).sort() : null);
	const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

	const admin = await t.adminLogin();
	const clean = async () => {
		for (const x of TITLES) await call('DELETE', '/api/tiddlers/' + enc(x), admin);
		for (const u of USERS) await call('DELETE', '/api/admin/users/' + u, admin);
		for (const g of [HR, ENG]) await call('DELETE', '/api/admin/groups/' + g + '?force=true', admin);
	};
	t.onCleanup(clean);
	await clean();

	const policy = t.health.ungroupedPolicy;
	check('health reports ungroupedPolicy (admin | everyone)', policy === 'admin' || policy === 'everyone', t.health);
	const NONE_VISIBLE = policy === 'everyone';

	// ---- test groups and users through the admin API ----
	// public: a user only SEES group names that are public or their own (step 08b)
	for (const g of [HR, ENG]) await call('POST', '/api/admin/groups', admin, { name: g, visibility: 'public' });
	const mkUser = (u, groups, def) => call('POST', '/api/admin/users', admin, { username: u, password: u + '-pass-1', groups, defaultGroup: def });
	await mkUser('zz_g_hr', [HR], HR);
	await mkUser('zz_g_eng', [ENG], ENG);
	await mkUser('zz_g_both', [HR, ENG], ENG);
	let r = await mkUser('zz_g_none', [], null);
	check('test users created (one without any group)', r.status === 200, r.json);
	const tokens = {};
	for (const u of USERS) tokens[u.replace('zz_g_', '')] = await t.login(u, u + '-pass-1');
	check('test users can log in', Object.keys(tokens).every(k => !!tokens[k]), Object.keys(tokens).filter(k => !tokens[k]));
	const { hr, eng, both, none } = tokens;
	tokens.admin = admin;

	// ---- test tiddlers, created by the admin with explicit groups ----
	const mk = (x, groups) => call('PUT', '/api/tiddlers/' + enc(x), admin, { text: 'zzsecretword in ' + x, tags: [], groups });
	r = await mk('zz_g_hr', [HR]);
	check('admin creates a tiddler with groups [' + HR + ']', r.status === 200 && same(r.data.tiddler.groups, [HR]), r.json);
	await mk('zz_g_eng', [ENG]);
	await mk('zz_g_both', [HR, ENG]);
	r = await mk('zz_g_none', []);
	check('admin creates a tiddler with NO group', r.status === 200 && r.data.tiddler.groups.length === 0, r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_admin_default', admin, { text: 'x' });
	check('admin creating without "groups" -> no group (admin-only)', r.status === 200 && r.data.tiddler.groups.length === 0, r.json);
	await call('DELETE', '/api/tiddlers/zz_g_admin_default', admin);

	const expectList = {
		admin: ['zz_g_both', 'zz_g_eng', 'zz_g_hr', 'zz_g_none'],
		hr: ['zz_g_both', 'zz_g_hr'].concat(NONE_VISIBLE ? ['zz_g_none'] : []).sort(),
		eng: ['zz_g_both', 'zz_g_eng'].concat(NONE_VISIBLE ? ['zz_g_none'] : []).sort(),
		both: ['zz_g_both', 'zz_g_eng', 'zz_g_hr'].concat(NONE_VISIBLE ? ['zz_g_none'] : []).sort(),
		none: NONE_VISIBLE ? ['zz_g_none'] : []
	};

	// ---- list and search per user ----
	for (const who of ['admin', 'hr', 'eng', 'both', 'none']) {
		r = await call('GET', '/api/tiddlers', tokens[who]);
		check('list as ' + who.padEnd(5) + ' = ' + JSON.stringify(expectList[who]), same(list(r), expectList[who]), list(r));
		r = await call('GET', '/api/search?q=zzsecretword', tokens[who]);
		check('search as ' + who.padEnd(5) + ' finds only the same tiddlers', same(list(r), expectList[who]), list(r));
	}
	r = await call('GET', '/api/search?q=' + enc('zzsecretword in zz_g_eng'), hr);
	check('search: hr cannot find the text of an eng tiddler (no snippet leak)', Array.isArray(r.data) && r.data.length === 0 && r.text.indexOf('zz_g_eng') === -1, r.json);

	// ---- open ----
	r = await call('GET', '/api/tiddlers/zz_g_eng', hr);
	const missing = await call('GET', '/api/tiddlers/zz_g_does_not_exist', hr);
	check('hr opening an eng tiddler: 404 "Tiddler not found"', r.status === 404 && r.msg === 'Tiddler not found', r.json);
	check('...exactly the same reply as for a tiddler that does not exist', missing.status === 404 && missing.msg === r.msg);
	r = await call('GET', '/api/tiddlers/zz_g_hr', hr);
	check('hr opening an hr tiddler: 200, groups in the reply', r.status === 200 && same(r.data.groups, [HR]), r.json);
	r = await call('GET', '/api/tiddlers/zz_g_both', eng);
	check('eng opening an hr+eng tiddler: 200', r.status === 200, r.json);
	r = await call('GET', '/api/tiddlers/zz_g_none', hr);
	check('hr opening a tiddler with no group: ' + (NONE_VISIBLE ? '200 (policy everyone)' : '404 (admin-only)'), r.status === (NONE_VISIBLE ? 200 : 404), r.json);
	r = await call('GET', '/api/tiddlers/zz_g_none', admin);
	check('admin opening a tiddler with no group: 200', r.status === 200, r.json);

	// ---- edit ----
	r = await call('PUT', '/api/tiddlers/zz_g_eng', hr, { text: 'overwritten by hr' });
	check('hr overwriting an eng tiddler: 404', r.status === 404, r.json);
	r = await call('GET', '/api/tiddlers/zz_g_eng', admin);
	check('...and the eng tiddler is unchanged', !!r.data && r.data.text === 'zzsecretword in zz_g_eng', r.data);
	r = await call('PUT', '/api/tiddlers/zz_g_hr', hr, { text: 'sneaky edit', groups: [ENG] });
	check('hr (not the owner) moving an hr tiddler to eng: 403', r.status === 403, r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_hr', hr, { text: 'edited by hr' });
	check('hr editing an hr tiddler (text only): 200', r.status === 200, r.json);
	r = await call('GET', '/api/tiddlers/zz_g_hr', admin);
	check('...groups stay [' + HR + '], new text saved, refused edit not saved', !!r.data && same(r.data.groups, [HR]) && r.data.text === 'edited by hr', r.data);
	r = await call('PUT', '/api/tiddlers/zz_g_none', hr, { text: 'x' });
	check('hr writing to a no-group tiddler: ' + (NONE_VISIBLE ? '200' : '404'), r.status === (NONE_VISIBLE ? 200 : 404), r.json);
	if (NONE_VISIBLE) await mk('zz_g_none', []);
	r = await call('PUT', '/api/tiddlers/zz_g_hr', admin, { text: 'admin moved it', groups: [ENG, HR] });
	r = await call('GET', '/api/tiddlers/zz_g_hr', admin);
	check('admin CAN change groups (hr -> eng,hr)', !!r.data && same(r.data.groups, [ENG, HR]), r.data);
	await call('PUT', '/api/tiddlers/zz_g_hr', admin, { text: 'zzsecretword in zz_g_hr', groups: [HR] });

	// ---- create ----
	r = await call('PUT', '/api/tiddlers/zz_g_new_hr', hr, { text: 'new' });
	check('hr creating a tiddler: gets group [' + HR + ']', r.status === 200 && same(r.data.tiddler.groups, [HR]), r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_new_both', both, { text: 'new' });
	check('hr+eng user creating: gets the DEFAULT group [' + ENG + ']', r.status === 200 && same(r.data.tiddler.groups, [ENG]), r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_new_both2', both, { text: 'new', groups: [HR] });
	check('hr+eng user asking for [' + HR + ']: gets it (one of their own groups)', r.status === 200 && same(r.data.tiddler.groups, [HR]), r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_new_hr2', hr, { text: 'new', groups: [ENG, 'zz-g-nosuch'] });
	check('hr asking for groups they are not in: ignored, gets [' + HR + ']', r.status === 200 && same(r.data.tiddler.groups, [HR]), r.json);
	r = await call('PUT', '/api/tiddlers/zz_g_new_none', none, { text: 'new' });
	check('user with NO group creating: 403 "not a member of any group"', r.status === 403 && /not a member of any group/.test(r.msg), r.json);
	r = await call('GET', '/api/tiddlers/zz_g_new_none', admin);
	check('...and nothing was stored', r.status === 404);

	// ---- a name clash must not reveal hidden titles (file storage only) ----
	if (t.fileStorage) {
		await call('PUT', '/api/tiddlers/' + enc('zz_g_x/y'), admin, { text: 'secret', groups: [] });
		r = await call('PUT', '/api/tiddlers/' + enc('zz_g_x_y'), hr, { text: 'x' });
		check('file-name collision with a hidden tiddler: 409 WITHOUT its title', r.status === 409 && r.text.indexOf('zz_g_x/y') === -1, r.json);
		await call('DELETE', '/api/tiddlers/' + enc('zz_g_x/y'), admin);
	} else {
		t.skip('file-name collision with a hidden tiddler', 'server does not store files');
	}

	// ---- delete ----
	r = await call('DELETE', '/api/tiddlers/zz_g_eng', hr);
	check('hr deleting an eng tiddler: 404', r.status === 404, r.json);
	r = await call('GET', '/api/tiddlers/zz_g_eng', admin);
	check('...the eng tiddler still exists', r.status === 200);
	r = await call('DELETE', '/api/tiddlers/zz_g_new_hr', hr);
	check('hr deleting own hr tiddler: 200', r.status === 200, r.json);

	// ---- membership changes apply immediately ----
	r = await call('PUT', '/api/admin/users/zz_g_hr', admin, { groups: [ENG], defaultGroup: ENG });
	check('admin moves zz_g_hr from hr to eng', r.status === 200, r.json);
	r = await call('GET', '/api/tiddlers', hr);
	const seen = (list(r) || []).filter(x => !x.startsWith('zz_g_new'));
	check('...sees the eng tiddlers at once (no new login)', same(seen, ['zz_g_both', 'zz_g_eng'].concat(NONE_VISIBLE ? ['zz_g_none'] : []).sort()), seen);
	r = await call('GET', '/api/tiddlers/zz_g_hr', hr);
	check('...and the hr tiddler is gone for them (404)', r.status === 404, r.json);
}

module.exports = { name: 'groups', modes: ['users'], description: 'group access: list, search, open, edit, create, delete', run };
