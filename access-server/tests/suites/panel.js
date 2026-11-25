/**
 * panel - the admin panel files are served correctly and safely (/admin/), and the
 * admin API answers with the fields the panel shows.
 * (was verify/panel_check.js, step 08; unchanged checks)
 */
const XSS = '<img src=x onerror=alert(1)>';
const XSS_TITLE = 'zz_panel ' + XSS;

async function run(t) {
	const { check, enc } = t;
	const ADMIN = t.config.admin;
	const call = (m, p, token, body) => t.call(m, p, { token, body });
	const raw = async (p, opts) => {
		const r = await t.call((opts && opts.method) || 'GET', p, { redirect: 'manual' });
		return { status: r.status, headers: r.headers, text: r.text };
	};
	const cleanTok = await t.adminLogin();
	const clean = async () => {
		await call('DELETE', '/api/tiddlers/' + enc(XSS_TITLE), cleanTok);
		await call('DELETE', '/api/admin/groups/zz-panel?force=true', cleanTok);
	};
	t.onCleanup(clean);
	await clean();

	// ---- the files are served ----
	let r = await raw('/admin');
	check('/admin redirects to /admin/', r.status >= 301 && r.status <= 308 && /\/admin\/$/.test(r.headers.get('location') || ''),
		{ status: r.status, location: r.headers.get('location') });

	r = await raw('/admin/');
	check('/admin/ -> 200 HTML page', r.status === 200 && /text\/html/.test(r.headers.get('content-type') || ''), r.status);
	check('page loads admin.js and admin.css', r.text.indexOf('src="admin.js"') !== -1 && r.text.indexOf('href="admin.css"') !== -1);
	const csp = r.headers.get('content-security-policy') || '';
	check('Content-Security-Policy: only own scripts', /script-src 'self'/.test(csp) && /default-src 'none'/.test(csp), csp);
	check('Content-Security-Policy: cannot be framed', /frame-ancestors 'none'/.test(csp) && r.headers.get('x-frame-options') === 'DENY');
	check('X-Content-Type-Options: nosniff', r.headers.get('x-content-type-options') === 'nosniff');
	check('page has no inline script', !/<script(?![^>]*\bsrc=)[^>]*>/i.test(r.text));
	check('page has no inline event handlers or style attributes', !/\son[a-z]+\s*=/i.test(r.text) && !/\sstyle\s*=/i.test(r.text));

	r = await raw('/admin/admin.js');
	check('/admin/admin.js -> 200 JavaScript', r.status === 200 && /javascript/.test(r.headers.get('content-type') || ''), r.headers.get('content-type'));
	const js = r.text;
	check('admin.js never inserts HTML (no innerHTML/outerHTML/insertAdjacentHTML/document.write)',
		!/innerHTML|outerHTML|insertAdjacentHTML|document\.write/.test(js.replace(/^\s*\*.*$/gm, '').replace(/\/\/.*$/gm, '')));
	check('admin.js has no eval / new Function', !/\beval\s*\(|new Function\s*\(/.test(js));
	check('admin.js keeps the token in sessionStorage (not localStorage)', /sessionStorage/.test(js) && !/localStorage/.test(js));

	r = await raw('/admin/admin.css');
	check('/admin/admin.css -> 200 CSS', r.status === 200 && /text\/css/.test(r.headers.get('content-type') || ''));

	r = await raw('/admin/missing.js');
	let j = null; try { j = JSON.parse(r.text); } catch (e) {}
	check('unknown file -> 404 in the envelope', r.status === 404 && j && j.RESP === 'ERROR', r.status);

	r = await raw('/admin/%2e%2e/server.js');
	check('no access to server files via /admin/../', r.status === 404 || r.status === 403, r.status);
	r = await raw('/admin/..%2fserver.js');
	check('no access to server files via encoded slash', r.status === 404 || r.status === 403, r.status);

	r = await raw('/admin/', { method: 'POST' });
	check('POST /admin/ is not served as a file', r.status === 404, r.status);

	// ---- the API still works next to it ----
	r = await call('GET', '/api/tiddlers');
	check('API still needs a login (401)', r.status === 401, r.status);

	// ---- what the panel needs from the API ----
	const admin = await t.adminLogin();
	r = await call('GET', '/api/me', admin);
	check('/api/me says isAdmin', r.status === 200 && r.data.isAdmin === true, r.data);

	r = await call('POST', '/api/admin/groups', admin, { name: 'zz-panel', description: XSS });
	check('group with an HTML-looking description can be created', r.status === 200, r.json);
	r = await call('PUT', '/api/tiddlers/' + enc(XSS_TITLE), admin, { text: 'panel test', groups: ['zz-panel'] });
	check('tiddler with an HTML-looking title can be stored', r.status === 200, r.json);

	r = await call('GET', '/api/admin/users', admin);
	const u = r.data && r.data.find(x => x.username === ADMIN);
	check('users list has the fields the panel shows', !!u && ['username', 'groups', 'defaultGroup', 'isAdmin', 'disabled', 'created'].every(k => k in u), u);
	check('users list never has password hashes', r.data && r.data.every(x => !('passwordHash' in x)));

	r = await call('GET', '/api/admin/groups', admin);
	const g = r.data && r.data.find(x => x.name === 'zz-panel');
	check('groups list has description and counts', !!g && g.description === XSS && g.users === 0 && g.tiddlers === 1, g);

	r = await call('GET', '/api/admin/tiddlers', admin);
	const tid = r.data && r.data.find(x => x.title === XSS_TITLE);
	check('tiddlers list has the title unchanged, groups and owner', !!tid && tid.groups.join() === 'zz-panel' && tid.owner === ADMIN, tid);

	r = await call('PUT', '/api/admin/tiddler-owner', admin, { titles: [XSS_TITLE], owner: null });
	check('bulk owner -> none', r.status === 200 && r.data.updated.length === 1, r.json);
	r = await call('PUT', '/api/admin/tiddler-groups', admin, { titles: [XSS_TITLE], groups: [], mode: 'set' });
	check('bulk set no group -> administrators only', r.status === 200 && r.data.updated[0].groups.length === 0, r.json);

	r = await call('DELETE', '/api/admin/groups/zz-panel', admin);
	check('deleting an unused group works without force', r.status === 200, r.json);
}

module.exports = { name: 'panel', modes: ['users'], description: 'admin panel files, security headers, fields the panel uses', run };
