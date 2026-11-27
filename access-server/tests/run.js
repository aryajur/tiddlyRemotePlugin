/**
 * Automated HTTP tests for the remote storage server (step 09).
 *
 * Talks to a RUNNING server over HTTP only, so the same tests check this Node server
 * now and the OpenResty + PostgreSQL server later. No npm packages needed (Node 18+).
 * The server's mode (apikey / users) is read from GET /health; only the suites for
 * that mode run. Every suite creates its own test users, groups and tiddlers
 * (names start with zz) and removes them at the end, also after a failure.
 *
 * Usage (from the access-server folder, server running in another window):
 *     node tests/run.js
 *     node tests/run.js --url http://localhost:3001 --admin admin --password admin-pass-123
 *     node tests/run.js --api-key your-secret-api-key          (API-key mode)
 *     node tests/run.js --only groups,requests                  (some suites)
 *     node tests/run.js --list                                  (show the suites)
 *     node tests/run.js --quiet                                 (only FAIL lines + summary)
 *     npm test                                                  (same as the first line)
 *
 * Users mode on an EMPTY data folder / database: the first administrator is created
 * with --admin / --password (the "login" suite tests the setup on the way).
 *
 * Exit code 0 = everything passed, 1 = something failed or the server was not reachable.
 */
const { createContext } = require('./lib/context');

const SUITES = [
	require('./suites/login'),      // first in users mode: may create the first administrator
	require('./suites/basics'),
	require('./suites/groups'),
	require('./suites/ownership'),
	require('./suites/admin'),
	require('./suites/requests'),
	require('./suites/panel'),
	require('./suites/hardening')   // step 10a: OpenResty only (skipped on the Node server)
];

function parseArgs(argv) {
	const config = {
		url: 'http://localhost:3001',
		admin: 'admin',
		password: 'admin-pass-123',
		apiKey: 'your-secret-api-key',
		only: null,
		list: false,
		quiet: false
	};
	for (let i = 0; i < argv.length; i++) {
		const a = argv[i];
		const next = () => {
			if (i + 1 >= argv.length) throw new Error('missing value after ' + a);
			return argv[++i];
		};
		if (a === '--url') config.url = next().replace(/\/+$/, '');
		else if (a === '--admin') config.admin = next().toLowerCase();
		else if (a === '--password') config.password = next();
		else if (a === '--api-key') config.apiKey = next();
		else if (a === '--only') config.only = next().split(',').map(s => s.trim()).filter(Boolean);
		else if (a === '--list') config.list = true;
		else if (a === '--quiet') config.quiet = true;
		else if (a === '--help' || a === '-h') config.help = true;
		else throw new Error('unknown option ' + a + ' (see --help)');
	}
	return config;
}

async function getHealth(url) {
	const res = await fetch(url + '/health');
	const json = await res.json();
	if (!json || !json.DATA || json.DATA.status !== 'ok') throw new Error('GET /health did not answer status ok');
	return json.DATA;
}

async function main() {
	let config;
	try {
		config = parseArgs(process.argv.slice(2));
	} catch (e) {
		console.log(e.message);
		return 1;
	}
	if (config.help) {
		console.log(require('fs').readFileSync(__filename, 'utf8').split('*/')[0].replace(/^\/\*\*|^ \* ?/gm, ''));
		return 0;
	}
	if (config.list) {
		for (const s of SUITES) console.log(s.name.padEnd(10) + ' [' + s.modes.join(', ') + ']  ' + s.description);
		return 0;
	}
	if (config.only) {
		const unknown = config.only.filter(n => !SUITES.some(s => s.name === n));
		if (unknown.length) {
			console.log('Unknown suite(s): ' + unknown.join(', ') + ' (see --list)');
			return 1;
		}
	}

	let health;
	try {
		health = await getHealth(config.url);
	} catch (e) {
		console.log('Cannot reach the server at ' + config.url + ': ' + e.message);
		console.log('Start it first (see the README), or give the address with --url.');
		return 1;
	}
	const mode = health.authMode;
	console.log('Server   : ' + config.url);
	console.log('Mode     : ' + mode + (health.storage ? '   storage: ' + health.storage : ''));
	if (mode === 'users') console.log('Admin    : ' + config.admin + (health.setupRequired ? '  (no users yet: will be created)' : ''));
	console.log('');

	// Users mode with existing users: the administrator must be able to log in, or no suite can run
	if (mode === 'users' && !health.setupRequired) {
		const probe = createContext(config, health, 'probe');
		const token = await probe.login(config.admin, config.password);
		if (!token) {
			console.log('Cannot log in as administrator "' + config.admin + '" with the given password.');
			console.log('Give the right one:  node tests/run.js --admin <name> --password <password>');
			return 1;
		}
		await probe.call('POST', '/api/logout', { token });
	}

	const results = [];
	for (const suite of SUITES) {
		if (config.only && config.only.indexOf(suite.name) === -1) continue;
		if (suite.modes.indexOf(mode) === -1) continue;
		console.log('== ' + suite.name + ' - ' + suite.description);
		// /health can change during the run (setupRequired), so ask again per suite
		let h = health;
		try { h = await getHealth(config.url); } catch (e) { /* keep the first answer */ }
		const t = createContext(config, h, suite.name);
		try {
			await suite.run(t);
		} catch (e) {
			t.check('suite ran to the end without an unexpected error', false, e.message);
		}
		for (const fn of t._cleanups.reverse()) {
			try { await fn(); } catch (e) { /* best effort */ }
		}
		const c = t._counts;
		console.log('   ' + suite.name + ': ' + c.passed + ' passed, ' + c.failed + ' failed' + (c.skipped ? ', ' + c.skipped + ' skipped' : '') + '\n');
		results.push({ name: suite.name, counts: c });
	}

	if (!results.length) {
		console.log('No suite matches mode "' + mode + '"' + (config.only ? ' and --only ' + config.only.join(',') : '') + '.');
		return 1;
	}

	const total = results.reduce((a, r) => ({
		passed: a.passed + r.counts.passed, failed: a.failed + r.counts.failed, skipped: a.skipped + r.counts.skipped
	}), { passed: 0, failed: 0, skipped: 0 });

	console.log('SUMMARY (' + mode + ' mode)');
	for (const r of results) {
		const c = r.counts;
		console.log('  ' + (c.failed ? 'FAIL' : 'ok  ') + ' ' + r.name.padEnd(10) + String(c.passed).padStart(4) + ' passed' +
			(c.failed ? ', ' + c.failed + ' failed' : '') + (c.skipped ? ', ' + c.skipped + ' skipped' : ''));
	}
	console.log('');
	if (total.failed === 0) {
		console.log('ALL ' + total.passed + ' TESTS PASSED' + (total.skipped ? ' (' + total.skipped + ' skipped)' : ''));
		return 0;
	}
	console.log(total.failed + ' TEST(S) FAILED, ' + total.passed + ' passed');
	for (const r of results) for (const f of r.counts.failures) console.log('  [' + r.name + '] ' + f);
	return 1;
}

main().then(code => { process.exitCode = code; }, e => {
	console.log('Unexpected error: ' + (e && e.stack || e));
	process.exitCode = 1;
});
