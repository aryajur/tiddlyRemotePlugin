/**
 * basics - the tiddler API every server must offer: envelope, CORS, list, get, save,
 * search, delete, special titles, bad requests, big tiddlers.
 * (was verify/server_check.js, step 03; now runs in BOTH modes)
 *
 * API-key mode: requests carry X-API-Key (--api-key).
 * Users mode  : requests carry the administrator's login token.
 * The file-name collision checks only apply to servers that store tiddlers as files.
 */
const { isEnvelope } = require('../lib/context');

const TITLES = ['zz_b_one', 'zz_b_a/b: c?', 'zz_b_x/y', 'zz_b_x_y', 'zz_b_big', 'zz_b_unicode äöü €'];

async function run(t) {
	const { check, enc } = t;
	const users = t.mode === 'users';
	const auth = users ? { token: await t.adminLogin() } : { key: t.config.apiKey };
	const call = (m, p, opts) => t.call(m, p, Object.assign({}, auth, opts || {}));
	const clean = async () => { for (const x of TITLES) await call('DELETE', '/api/tiddlers/' + enc(x)); };
	t.onCleanup(clean);
	await clean();

	// ---- health (no key / login needed) ----
	let r = await t.call('GET', '/health');
	check('health: 200 envelope, status ok', r.status === 200 && isEnvelope(r, 'OK', 200) && r.data.status === 'ok', r.json);
	check('health: reports authMode ' + t.mode, r.data && r.data.authMode === t.mode, r.data);

	// ---- CORS pre-flight ----
	r = await t.call('OPTIONS', '/api/tiddlers/x', { headers: { Origin: 'null', 'Access-Control-Request-Method': 'PUT' } });
	check('OPTIONS pre-flight: 204', r.status === 204, r.status);
	check('OPTIONS: allow-origin header present', !!r.headers.get('access-control-allow-origin'), r.headers.get('access-control-allow-origin'));
	const allowHeaders = r.headers.get('access-control-allow-headers') || '';
	check('OPTIONS: allows X-API-Key and Authorization', /X-API-Key/i.test(allowHeaders) && /Authorization/i.test(allowHeaders), allowHeaders);
	const allowMethods = r.headers.get('access-control-allow-methods') || '';
	check('OPTIONS: allows GET, POST, PUT, DELETE', ['GET', 'POST', 'PUT', 'DELETE'].every(m => allowMethods.indexOf(m) !== -1), allowMethods);

	// ---- unknown endpoint ----
	r = await call('GET', '/api/nothing-here');
	check('unknown endpoint: 404 envelope "Endpoint not found"', r.status === 404 && isEnvelope(r, 'ERROR', 404) && r.msg === 'Endpoint not found', r.json);

	// ---- without credentials ----
	r = await t.call('GET', '/api/tiddlers');
	if (users) check('no login: 401 "Login required"', r.status === 401 && isEnvelope(r, 'ERROR', 401) && r.msg === 'Login required', r.json);
	else check('no API key: 401 "Unauthorized"', r.status === 401 && isEnvelope(r, 'ERROR', 401) && r.msg === 'Unauthorized', r.json);
	r = users ? await t.call('GET', '/api/tiddlers', { token: 'f'.repeat(64) }) : await t.call('GET', '/api/tiddlers', { key: 'wrong' });
	check(users ? 'made-up token: 401' : 'wrong API key: 401', r.status === 401, r.status);
	check('error replies carry the CORS header too', !!r.headers.get('access-control-allow-origin'));

	// ---- list ----
	r = await call('GET', '/api/tiddlers');
	check('list: 200 envelope with array DATA', r.status === 200 && isEnvelope(r, 'OK', 200) && Array.isArray(r.data), r.json);

	// ---- create ----
	r = await call('PUT', '/api/tiddlers/zz_b_one', { body: { title: 'ignored', text: 'papaya77 first', tags: [], fields: { 'remote.storage': 'true' } } });
	check('PUT create: 200 envelope, success true', r.status === 200 && isEnvelope(r, 'OK', 200) && r.data.success === true, r.json);
	check('PUT: title taken from the URL', !!r.data && r.data.tiddler.title === 'zz_b_one', r.data);
	// A server with "signedEdits" signs with the logged-in user; others use "RemoteStorage"
	const signed = users && ((t.health && t.health.features) || []).indexOf('signedEdits') !== -1;
	const expectedModifier = signed ? t.config.admin.toLowerCase() : 'RemoteStorage';
	check('PUT: modifier "' + expectedModifier + '" and modified set', !!r.data && r.data.tiddler.modifier === expectedModifier && !!r.data.tiddler.modified, r.data);

	// ---- get ----
	r = await call('GET', '/api/tiddlers/zz_b_one');
	check('GET: 200 with text', r.status === 200 && r.data.text === 'papaya77 first', r.json);
	check('GET: empty tags stay an array []', !!r.data && Array.isArray(r.data.tags) && r.data.tags.length === 0, r.data && r.data.tags);
	check('GET: fields kept', !!r.data && r.data.fields && r.data.fields['remote.storage'] === 'true', r.data && r.data.fields);
	if (users) check('GET (users mode): groups is an array', !!r.data && Array.isArray(r.data.groups), r.data && r.data.groups);

	// ---- list contains it, without text ----
	r = await call('GET', '/api/tiddlers');
	const item = Array.isArray(r.data) && r.data.find(x => x.title === 'zz_b_one');
	check('list: contains the new tiddler, without its text', !!item && !('text' in item), item);
	check('list entry: tags is an array', !!item && Array.isArray(item.tags), item);

	// ---- update ----
	await call('PUT', '/api/tiddlers/zz_b_one', { body: { text: 'papaya77 second', tags: ['t1', 'two words'] } });
	r = await call('GET', '/api/tiddlers/zz_b_one');
	check('PUT update: new text and tags stored', !!r.data && r.data.text === 'papaya77 second' && r.data.tags.join('|') === 't1|two words', r.data);

	// ---- search ----
	r = await call('GET', '/api/search?q=' + enc('PAPAYA77'));
	const hit = Array.isArray(r.data) && r.data.find(x => x.title === 'zz_b_one');
	check('search: case-insensitive hit with snippet', !!hit && hit.snippet === 'papaya77 second', r.json);
	r = await call('GET', '/api/search?q=' + enc('no-such-word-xyz'));
	check('search: no hits -> empty array []', Array.isArray(r.data) && r.data.length === 0 && /"DATA":\[\]/.test(r.text), r.text);

	// ---- special characters in titles ----
	const special = 'zz_b_a/b: c?';
	r = await call('PUT', '/api/tiddlers/' + enc(special), { body: { text: 'special' } });
	check('title with / : ? -> PUT ok', r.status === 200, r.json);
	r = await call('GET', '/api/tiddlers/' + enc(special));
	check('title with / : ? -> GET returns the same title', !!r.data && r.data.title === special, r.json);
	const uni = 'zz_b_unicode äöü €';
	r = await call('PUT', '/api/tiddlers/' + enc(uni), { body: { text: 'ünïcödé text' } });
	r = await call('GET', '/api/tiddlers/' + enc(uni));
	check('non-English title and text: stored and returned unchanged', r.status === 200 && r.data.title === uni && r.data.text === 'ünïcödé text', r.json);

	// ---- two titles, one file name (file storage only) ----
	if (t.fileStorage) {
		await call('PUT', '/api/tiddlers/' + enc('zz_b_x/y'), { body: { text: 'first' } });
		r = await call('PUT', '/api/tiddlers/' + enc('zz_b_x_y'), { body: { text: 'second' } });
		check('file-name collision: 409 Conflict', r.status === 409 && isEnvelope(r, 'ERROR', 409), r.json);
		r = await call('GET', '/api/tiddlers/' + enc('zz_b_x/y'));
		check('collision: original tiddler untouched', !!r.data && r.data.text === 'first', r.json);
		r = await call('GET', '/api/tiddlers/' + enc('zz_b_x_y'));
		check('collision: other title not readable through the shared file', r.status === 404, r.json);
	} else {
		await call('PUT', '/api/tiddlers/' + enc('zz_b_x/y'), { body: { text: 'first' } });
		r = await call('PUT', '/api/tiddlers/' + enc('zz_b_x_y'), { body: { text: 'second' } });
		check('similar titles (x/y and x_y) are two separate tiddlers', r.status === 200, r.json);
		r = await call('GET', '/api/tiddlers/' + enc('zz_b_x/y'));
		check('...the first one is unchanged', !!r.data && r.data.text === 'first', r.json);
	}

	// ---- bad requests ----
	r = await call('PUT', '/api/tiddlers/zz_b_one', { rawBody: '{not json' });
	check('invalid JSON body: 400 envelope', r.status === 400 && isEnvelope(r, 'ERROR', 400), r.json);
	r = await call('PUT', '/api/tiddlers/zz_b_one', { body: [1, 2] });
	check('array body: 400', r.status === 400, r.json);
	r = await call('PUT', '/api/tiddlers/zz_b_one');
	check('empty body: 400', r.status === 400, r.json);
	r = await call('POST', '/api/tiddlers/zz_b_one', { body: {} });
	check('wrong method (POST): 405 envelope', r.status === 405 && isEnvelope(r, 'ERROR', 405), r.json);
	r = await call('GET', '/api/tiddlers/%E0%A4%A');
	check('malformed %-encoding in the title: 400', r.status === 400, r.json);

	// ---- bigger tiddler (2 MB) ----
	const big = 'x'.repeat(2 * 1024 * 1024);
	r = await call('PUT', '/api/tiddlers/zz_b_big', { body: { text: big } });
	check('2 MB tiddler: accepted', r.status === 200, r.status);
	r = await call('GET', '/api/tiddlers/zz_b_big');
	check('2 MB tiddler: comes back complete', !!r.data && r.data.text.length === big.length, r.data && r.data.text && r.data.text.length);

	// ---- delete ----
	r = await call('DELETE', '/api/tiddlers/zz_b_one');
	check('DELETE: 200 success', r.status === 200 && r.data.success === true, r.json);
	r = await call('GET', '/api/tiddlers/zz_b_one');
	check('after DELETE: GET 404 "Tiddler not found"', r.status === 404 && r.msg === 'Tiddler not found', r.json);
	r = await call('DELETE', '/api/tiddlers/zz_b_one');
	check('DELETE again: 404', r.status === 404, r.json);
}

module.exports = { name: 'basics', modes: ['apikey', 'users'], description: 'tiddler API, envelope, CORS, search, bad requests', run };
