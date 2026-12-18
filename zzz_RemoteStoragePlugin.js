/***
|Name|zzz_RemoteStoragePlugin|
|Description|Store tiddlers on a remote server instead of in the HTML file (loads after other plugins)|
|Version|1.17.1|
|Author|Assistant|
|~CoreVersion|2.6.6|
|Type|plugin|
|License|BSD|
!!!!!Code
***/
//{{{
version.extensions.RemoteStoragePlugin = { major: 1, minor: 17, revision: 1, date: new Date(2026, 11, 18) };

(function($) {

// Configuration
config.extensions.RemoteStorage = {
	serverUrl: '', // Set this to your remote server URL
	apiKey: '', // Optional API key for authentication
	cacheTimeout: 300000, // 5 minutes cache timeout
	autoSync: true, // Automatically sync remote tiddlers
	lazyLoading: true, // Load remote tiddlers only when opened
	cache: {}, // Local cache for remote tiddlers
	pendingChanges: {}, // Queue for offline changes
	isOnline: true,
	lastSyncTime: 0, // Track when we last synced the remote list
	lastUser: '', // Who was logged in last in this browser (kept after logout, step 10b)
	searchRemote: true, // Enable remote search
	authToken: '', // Login token for servers with user accounts (empty = not logged in)
	username: '', // Logged-in user (servers with user accounts)
	userGroups: [], // Groups of the logged-in user (from the server)
	isAdmin: false, // Logged-in user is an administrator
	defaultGroup: '', // Logged-in user's default group (pre-selected in the group picker)
	myAccess: null, // Last answer of GET /api/me/access (shown in the settings panel)
	companyGroups: null, // Last answer of GET /api/me/groups: groups I can see / ask to join (step 08c)
	serverInfo: null, // {url, authMode} learned from GET /health: does the server have user logins? (step 08d)
	notified: {}, // Messages already shown once (avoid repeating the same warning)
	savingTiddler: false // true while TiddlyWiki's saveTiddler runs (see store.saveTiddler override)
};

// Server replies may be wrapped in the standard envelope {RESP, CODE, MSG, DATA, META}
// (OpenResty server) or be raw JSON (Node example server). Return the useful part of either.
config.extensions.RemoteStorage.unwrap = function(data) {
	if(data && typeof data === 'object' && !Array.isArray(data) &&
	   data.hasOwnProperty('RESP') && data.hasOwnProperty('DATA')) {
		return data.DATA;
	}
	return data;
};

// Build the HTTP headers for a server request: API key (if any) and login token (if any)
config.extensions.RemoteStorage.getAuthHeaders = function(apiKey) {
	var headers = {};
	if(apiKey) headers['X-API-Key'] = apiKey;
	if(this.authToken) headers['Authorization'] = 'Bearer ' + this.authToken;
	return headers;
};

// Best error text for a failed request: the server's own message if it sent one
// (envelope MSG or Node {error}), otherwise the HTTP status text
config.extensions.RemoteStorage.errorText = function(xhr) {
	try {
		var body = JSON.parse(xhr.responseText);
		if(body && (body.MSG || body.error)) return body.MSG || body.error;
	} catch(e) {}
	return xhr.statusText;
};

//--
//-- Login session (servers with user accounts, e.g. access-server with AUTH_MODE=users)
//-- API-key servers never need any of this: authToken simply stays empty.
//--

// Remember who is logged in (token + name survive a page reload; groups come from the server)
config.extensions.RemoteStorage.setUser = function(user) {
	user = user || {};
	this.username = user.username || this.username || '';
	this.userGroups = user.groups || [];
	this.isAdmin = !!user.isAdmin;
	this.defaultGroup = user.defaultGroup || '';
	// Edits are signed with the login name (see "Edits are signed with the login name")
	if(typeof this.applyUserName === 'function') this.applyUserName();
};

config.extensions.RemoteStorage.saveSession = function() {
	if(window.localStorage) {
		localStorage.setItem('RemoteStorage.authToken', this.authToken);
		localStorage.setItem('RemoteStorage.username', this.username);
		if(this.username) {
			this.lastUser = this.username;
			localStorage.setItem('RemoteStorage.lastUser', this.username);
		}
	}
};

config.extensions.RemoteStorage.clearSession = function() {
	this.authToken = '';
	this.username = '';
	this.userGroups = [];
	this.isAdmin = false;
	this.defaultGroup = '';
	this.myAccess = null;
	this.companyGroups = null;
	if(window.localStorage) {
		localStorage.removeItem('RemoteStorage.authToken');
		localStorage.removeItem('RemoteStorage.username');
	}
	// After a logout edits stay signed with the last user's name
	if(typeof this.applyUserName === 'function') this.applyUserName();
};

// Show a message only once until the next login (search runs on every keystroke)
config.extensions.RemoteStorage.notifyOnce = function(key, message) {
	if(this.notified[key]) return;
	this.notified[key] = true;
	displayMessage(message);
};

// Called for every failed request. A 401 from OUR server means the login is missing,
// expired, ended by logout elsewhere, or the user was disabled.
// Content already in the browser is kept, so an unsaved edit is never lost.
config.extensions.RemoteStorage.checkUnauthorized = function(xhr, url) {
	if(!xhr || xhr.status !== 401) return false;
	// Ignore answers from another server (e.g. "Test Connection" with a URL not yet saved)
	if(url && this.serverUrl && url.indexOf(this.serverUrl) !== 0) return false;
	if(this.authToken) {
		this.clearSession();
		this.notifyOnce('auth', "Your login has expired or was ended. Please log in again: My account (main menu) or backstage -> remote storage");
		this.refreshViews();
	} else {
		this.notifyOnce('auth', "The remote server needs a login (or a correct API key): My account (main menu) or backstage -> remote storage");
	}
	return true;
};

// POST /api/login. callback(ok, message)
config.extensions.RemoteStorage.login = function(username, password, callback) {
	var rs = this;
	if(!rs.serverUrl) {
		callback(false, 'Enter the Server URL and click Save Settings first');
		return;
	}
	$.ajax({
		url: rs.serverUrl + '/api/login',
		type: 'POST',
		contentType: 'application/json',
		data: JSON.stringify({ username: username, password: password }),
		success: function(data) {
			data = rs.unwrap(data);
			if(!data || !data.token) {
				callback(false, 'Unexpected reply from the server');
				return;
			}
			// A DIFFERENT person logs in (a shared PC): nothing of the previous user may
			// stay visible - remove the remote tiddlers in this browser first (step 10b).
			// The new user's own list is loaded right after. Changes the previous user had
			// not sent yet are not sent under the new name.
			var newUser = (data.user && data.user.username) || String(username).toLowerCase();
			if(rs.lastUser !== newUser) {
				rs.removeRemoteTiddlersLocally();
				if(rs.lastUser && Object.keys(rs.pendingChanges).length) {
					displayMessage(Object.keys(rs.pendingChanges).length + " change(s) of " + rs.lastUser +
						" that were not sent to the server have been discarded (they belong to that user).");
					rs.pendingChanges = {};
					if(window.localStorage) localStorage.setItem('RemoteStorage.pendingChanges', JSON.stringify(rs.pendingChanges));
				}
			}
			rs.authToken = data.token;
			rs.username = '';
			rs.setUser(data.user);
			rs.notified = {};
			rs.cache = {};
			rs.myAccess = null;
			rs.companyGroups = null;
			rs.saveSession();
			callback(true);
			rs.syncRemoteList();
		},
		error: function(xhr) {
			var message;
			if(xhr.status === 0) message = 'Cannot reach the server';
			else if(xhr.status === 404) message = 'This server does not support user login (it uses an API key)';
			else message = rs.errorText(xhr);
			callback(false, message);
		}
	});
};

// GET /api/me: refresh name/groups of a saved login (e.g. after a page reload).
// 401 -> the saved login is no longer valid. Any other error (server down, API-key
// server without /api/me) keeps the login. Always calls callback.
config.extensions.RemoteStorage.refreshMe = function(callback) {
	var rs = this;
	if(!rs.authToken || !rs.serverUrl) {
		if(callback) callback();
		return;
	}
	var url = rs.serverUrl + '/api/me';
	$.ajax({
		url: url,
		type: 'GET',
		headers: rs.getAuthHeaders(rs.apiKey),
		success: function(data) {
			rs.setUser(rs.unwrap(data));
			if(callback) callback();
		},
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			if(callback) callback();
		}
	});
};

// Remove every remote tiddler from THIS BROWSER only. Uses TiddlyWiki's own delete
// (originalDeleteTiddler): the overridden store.deleteTiddler would also delete them
// ON THE SERVER. Returns the number removed.
config.extensions.RemoteStorage.removeRemoteTiddlersLocally = function() {
	var titles = [];
	store.forEachTiddler(function(title, tiddler) {
		if(tiddler.isRemote()) titles.push(title);
	});
	var wasDirty = store.isDirty();
	for(var i = 0; i < titles.length; i++) {
		if(story.getTiddler(titles[i])) story.closeTiddler(titles[i], false);
		originalDeleteTiddler.call(store, titles[i]);
	}
	this.cache = {};
	// Search results (SearchOptionsPlugin's "SearchResults" tiddler) may still list the
	// removed titles: close it, and redraw open tiddlers that showed or linked them (step 10b)
	if(titles.length) {
		if(story.getTiddler && story.getTiddler('SearchResults')) story.closeTiddler('SearchResults', false);
		if(typeof story.refreshAllTiddlers === 'function') story.refreshAllTiddlers();
	}
	// SearchOptionsPlugin (and TiddlyWiki) also list found titles in the MESSAGE AREA at the
	// top ("1 tiddlers found matching ..."): clear it too, so no removed title stays visible
	// (1.15.1). Messages shown after this (e.g. "Logged out ...") appear normally.
	if(titles.length && typeof clearMessage === 'function') clearMessage();
	// The low-level delete above does not tell TiddlyWiki to redraw its lists: the sidebar
	// (Timeline, All) and search result popups kept the removed titles until F5 (1.15.1)
	if(titles.length) {
		if(typeof Popup !== 'undefined' && Popup && typeof Popup.remove === 'function') Popup.remove();
		if(typeof store.notifyAll === 'function') store.notifyAll();
	}
	// Removing them is not a change the user has to save
	store.setDirty(wasDirty);
	return titles.length;
};

// Log out: end the login on the server, forget it here, remove remote tiddlers from
// this browser (they stay on the server). Returns false if the user cancelled.
config.extensions.RemoteStorage.logout = function() {
	var rs = this;
	var pending = Object.keys(rs.pendingChanges).length;
	if(pending > 0 && !confirm("You have " + pending + " change(s) not yet sent to the server. " +
			"Logging out discards them. Continue?")) {
		return false;
	}
	if(rs.authToken && rs.serverUrl) {
		// Best effort: the token is forgotten here even if the server cannot be reached
		$.ajax({ url: rs.serverUrl + '/api/logout', type: 'POST', headers: rs.getAuthHeaders(rs.apiKey) });
	}
	rs.clearSession();
	rs.pendingChanges = {};
	if(window.localStorage) {
		localStorage.setItem('RemoteStorage.pendingChanges', JSON.stringify(rs.pendingChanges));
	}
	var removed = rs.removeRemoteTiddlersLocally();
	rs.notified = {};
	displayMessage("Logged out. " + removed + " remote tiddler(s) removed from this browser (they are still on the server).");
	return true;
};

//--
//-- Groups and ownership (step 07c; needs access-server step 07b or later)
//-- The server tells us each remote tiddler's groups and owner. We keep them in two
//-- display-only fields: remote.groups ("hr,eng") and remote.owner ("alice").
//-- They are never sent back as tiddler fields; the server decides groups and owner.
//--

// Copy groups/owner from a server reply (list entry or tiddler) into the local fields
// keepRevision: the text in this browser is NOT the one from this reply (a list sync of a
// loaded tiddler) - then its revision must stay the one the text belongs to (step 10b).
config.extensions.RemoteStorage.applyServerInfo = function(tiddler, info, keepRevision) {
	if(!tiddler || !info) return;
	if(!tiddler.fields) tiddler.fields = {};
	if(!keepRevision && info.hasOwnProperty('revision') && info.revision !== null && info.revision !== undefined) {
		tiddler.fields['remote.revision'] = String(info.revision);
	}
	if(info.hasOwnProperty('groups') && Array.isArray(info.groups)) {
		tiddler.fields['remote.groups'] = info.groups.join(',');
	}
	if(info.hasOwnProperty('owner')) {
		if(info.owner) tiddler.fields['remote.owner'] = info.owner;
		else delete tiddler.fields['remote.owner'];
	}
};

config.extensions.RemoteStorage.groupsOf = function(tiddler) {
	var g = tiddler && tiddler.fields && tiddler.fields['remote.groups'];
	return g ? g.split(',') : [];
};

// Why this user may NOT delete (or move to local) this remote tiddler, or null if allowed.
// Only checked when logged in to a server that reports groups/owner (otherwise the server decides).
config.extensions.RemoteStorage.deleteBlockedReason = function(tiddler) {
	if(!this.authToken || this.isAdmin || !tiddler || !tiddler.fields) return null;
	if(!tiddler.fields.hasOwnProperty('remote.groups')) return null;
	var owner = tiddler.fields['remote.owner'];
	if(owner === this.username) return null;
	return owner ?
		"Only the owner (" + owner + ") or an administrator can delete '" + tiddler.title + "'" :
		"Only an administrator can delete '" + tiddler.title + "' (it has no owner)";
};

// The groups the user can pick from: their own groups; administrators: every group
config.extensions.RemoteStorage.groupOptions = function(callback) {
	var rs = this;
	if(!rs.isAdmin) {
		callback(rs.userGroups.slice());
		return;
	}
	$.ajax({
		url: rs.serverUrl + '/api/admin/groups',
		type: 'GET',
		headers: rs.getAuthHeaders(rs.apiKey),
		success: function(data) {
			var list = rs.unwrap(data) || [];
			var names = [];
			for(var i = 0; i < list.length; i++) names.push(list[i].name);
			callback(names);
		},
		error: function() { callback(rs.userGroups.slice()); }
	});
};

// Small dialog with one checkbox per group. callback(groups) on OK, callback(null) on Cancel.
// allowNone: no group ticked is allowed (administrators: = administrators only).
config.extensions.RemoteStorage.chooseGroups = function(title, options, selected, allowNone, callback) {
	var rs = this;
	if(!options.length && !allowNone) {
		displayMessage("You are not a member of any group, so you cannot store tiddlers on the server. Ask an administrator.");
		callback(null);
		return;
	}
	if(rs.groupDialog) jQuery(rs.groupDialog).remove();
	var dlg = createTiddlyElement(document.body, 'div', null, 'remoteGroupDialog');
	rs.groupDialog = dlg;
	createTiddlyElement(dlg, 'h3', null, null, "Groups for '" + title + "'");
	createTiddlyElement(dlg, 'div', null, 'remoteGroupHint', allowNone ?
		'Members of the ticked groups can see and edit it. Nothing ticked = administrators only.' :
		'Members of the ticked groups can see and edit it.');
	var boxes = [];
	for(var i = 0; i < options.length; i++) {
		var row = createTiddlyElement(dlg, 'div', null, 'remoteGroupRow');
		var box = createTiddlyElement(row, 'input', null, null);
		box.type = 'checkbox';
		box.checked = selected.indexOf(options[i]) !== -1;
		createTiddlyElement(row, 'span', null, null, ' ' + options[i]);
		boxes.push({ group: options[i], box: box });
	}
	var close = function(result) {
		jQuery(dlg).remove();
		rs.groupDialog = null;
		callback(result);
	};
	createTiddlyButton(dlg, 'OK', 'Use the ticked groups', function() {
		var chosen = [];
		for(var j = 0; j < boxes.length; j++) {
			if(boxes[j].box.checked) chosen.push(boxes[j].group);
		}
		if(!chosen.length && !allowNone) {
			displayMessage('Tick at least one group');
			return false;
		}
		close(chosen);
		return false;
	});
	createTiddlyButton(dlg, 'Cancel', 'Change nothing', function() {
		close(null);
		return false;
	});
};

// GET /api/me/access -> this.myAccess. callback(ok, message)
config.extensions.RemoteStorage.loadMyAccess = function(callback) {
	var rs = this;
	var url = rs.serverUrl + '/api/me/access';
	$.ajax({
		url: url,
		type: 'GET',
		headers: rs.getAuthHeaders(rs.apiKey),
		success: function(data) {
			rs.myAccess = rs.unwrap(data);
			if(rs.myAccess) rs.setUser({ username: rs.myAccess.username, groups: rs.myAccess.groups,
				isAdmin: rs.myAccess.isAdmin, defaultGroup: rs.myAccess.defaultGroup });
			callback(true);
		},
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			callback(false, xhr.status === 404 ? 'This server does not support "My access" yet' : rs.errorText(xhr));
		}
	});
};

// ---- Company groups and join requests (step 08c, access-server 0.8.5+) ----
// Every logged-in user sees the PUBLIC groups and can ask to join them; an administrator
// approves or rejects in the admin panel (<server>/admin/).

// GET /api/me/groups -> this.companyGroups. callback(ok, message)
// If an administrator approved a request meanwhile, the user's groups changed: then the
// user details are refreshed and the remote list is synced, so the new group's tiddlers appear.
config.extensions.RemoteStorage.loadCompanyGroups = function(callback) {
	var rs = this;
	var url = rs.serverUrl + '/api/me/groups';
	$.ajax({
		url: url,
		type: 'GET',
		headers: rs.getAuthHeaders(rs.apiKey),
		success: function(data) {
			var info = rs.unwrap(data) || {};
			if(!info.groups) info.groups = [];
			rs.companyGroups = info;
			if(info.myGroups) {
				var added = [];
				for(var i = 0; i < info.myGroups.length; i++) {
					if(rs.userGroups.indexOf(info.myGroups[i]) === -1) added.push(info.myGroups[i]);
				}
				var changed = added.length || info.myGroups.length !== rs.userGroups.length;
				if(changed) {
					rs.userGroups = info.myGroups.slice();
					rs.myAccess = null; // out of date now
					if(added.length) displayMessage('You are now a member of: ' + added.join(', '));
					rs.refreshMe(function() { rs.syncRemoteList(); });
				}
			}
			callback(true);
		},
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			callback(false, xhr.status === 404 ? 'This server does not support company groups yet' : rs.errorText(xhr));
		}
	});
};

// POST /api/me/group-requests: ask to join a public group. callback(ok, requestOrMessage)
config.extensions.RemoteStorage.requestGroup = function(group, message, callback) {
	var rs = this;
	var url = rs.serverUrl + '/api/me/group-requests';
	$.ajax({
		url: url,
		type: 'POST',
		contentType: 'application/json',
		headers: rs.getAuthHeaders(rs.apiKey),
		data: JSON.stringify({ group: group, message: message || '' }),
		success: function(data) {
			var result = rs.unwrap(data) || {};
			callback(true, result.request);
		},
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			callback(false, rs.errorText(xhr));
		}
	});
};

// DELETE /api/me/group-requests/<id>: withdraw my waiting request. callback(ok, message)
config.extensions.RemoteStorage.cancelGroupRequest = function(id, callback) {
	var rs = this;
	var url = rs.serverUrl + '/api/me/group-requests/' + encodeURIComponent(id);
	$.ajax({
		url: url,
		type: 'DELETE',
		headers: rs.getAuthHeaders(rs.apiKey),
		success: function() { callback(true); },
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			callback(false, rs.errorText(xhr));
		}
	});
};

// PUT /api/me/tiddler-groups for a tiddler this user owns (admins: any). callback(ok, groupsOrMessage)
// ---- Edit conflicts (step 10b; needs a server with "revisions", e.g. OpenResty) ----
// Someone else saved this tiddler on the server since this browser loaded it. Nothing is
// lost: YOUR text is kept as a new LOCAL tiddler "<title> (my version <time>)", and the
// server's version is loaded into the original - compare them and save again.
config.extensions.RemoteStorage.handleConflict = function(tiddler, info) {
	var rs = this;
	var title = tiddler.title;
	var d = new Date();
	var pad = function(n) { return (n < 10 ? '0' : '') + n; };
	var copyTitle = title + ' (my version ' + d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) +
		' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + ')';
	var fields = {};
	for(var f in (tiddler.fields || {})) {
		if(tiddler.fields.hasOwnProperty(f) && f.indexOf('remote.') !== 0 && f.indexOf('server.') !== 0) fields[f] = tiddler.fields[f];
	}
	store.saveTiddler(copyTitle, copyTitle, tiddler.text, config.options.txtUserName, new Date(),
		tiddler.tags || [], fields);
	displayMessage("'" + title + "' was changed on the server by " + ((info && info.modifier) || 'someone else') +
		" while you edited it. Your version is kept as the local tiddler '" + copyTitle +
		"'; the server's version is loaded now. Compare them and save again.");
	rs.removeCachedTiddler(title);
	var adaptor = new RemoteStorageAdaptor();
	adaptor.getTiddler(title, {}, null, function(context) {
		if(context.status && context.tiddler) {
			context.tiddler.setRemote(true);
			var wasDirty = store.isDirty();
			store.addTiddler(context.tiddler);
			store.setDirty(wasDirty);
			if(story.getTiddler(title)) story.refreshTiddler(title, null, true);
		}
		story.displayTiddler(null, copyTitle);
	});
};

// ---- Own password (step 10b; needs a server with "passwordChange", e.g. OpenResty) ----
// callback(ok, message)
config.extensions.RemoteStorage.changePassword = function(currentPassword, newPassword, callback) {
	var rs = this;
	$.ajax({
		url: rs.serverUrl + '/api/me/password',
		type: 'PUT',
		contentType: 'application/json',
		headers: rs.getAuthHeaders(rs.apiKey),
		data: JSON.stringify({ currentPassword: currentPassword, newPassword: newPassword }),
		success: function() { callback(true); },
		error: function(xhr) {
			if(rs.checkUnauthorized(xhr, rs.serverUrl + '/api/me/password')) {
				callback(false, 'Your login has ended. Log in again.');
			} else if(xhr.status === 404) {
				callback(false, 'This server does not support changing your password here. Ask an administrator.');
			} else {
				callback(false, rs.errorText(xhr));
			}
		}
	});
};

config.extensions.RemoteStorage.setTiddlerGroups = function(title, groups, callback) {
	var rs = this;
	var url = rs.serverUrl + '/api/me/tiddler-groups';
	$.ajax({
		url: url,
		type: 'PUT',
		contentType: 'application/json',
		headers: rs.getAuthHeaders(rs.apiKey),
		data: JSON.stringify({ title: title, groups: groups }),
		success: function(data) {
			var result = rs.unwrap(data) || {};
			var local = store.fetchTiddler(title);
			if(local) rs.applyServerInfo(local, { groups: result.groups });
			rs.removeCachedTiddler(title);
			callback(true, result.groups || groups);
		},
		error: function(xhr) {
			rs.checkUnauthorized(xhr, url);
			callback(false, rs.errorText(xhr));
		}
	});
};

// Check online status
window.addEventListener('online', function() {
	config.extensions.RemoteStorage.isOnline = true;
	config.extensions.RemoteStorage.syncPendingChanges();
	config.extensions.RemoteStorage.syncRemoteList();
});

window.addEventListener('offline', function() {
	config.extensions.RemoteStorage.isOnline = false;
});

//--
//-- Toolbar command for remote storage toggle (define early)
//--
config.commands.remoteStorage = {
	text: "remote",
	tooltip: "Toggle remote storage for this tiddler",
	isEnabled: function(tiddler) {
		return config.extensions.RemoteStorage.serverUrl !== '';
	},
	handler: function(event, src, title) {
		var tiddler = store.fetchTiddler(title);
		if(!tiddler) return false;

		// The built-in server address (step 14c) belongs to this wiki file, never to the server
		if(title === config.extensions.RemoteStorage.BUILT_IN_URL_TIDDLER) {
			displayMessage('"' + title + '" holds the server address of this wiki file and stays local');
			return false;
		}

		var isRemote = tiddler.isRemote();

		// Moving back to local deletes it on the server: only the owner or an admin may (step 07c)
		var blocked = isRemote ? config.extensions.RemoteStorage.deleteBlockedReason(tiddler) : null;
		if(blocked) {
			displayMessage(blocked.replace('delete', 'move back to local storage'));
			return false;
		}

		if(confirm((isRemote ? "Move this tiddler to local storage?" : "Move this tiddler to remote storage?"))) {
			// Clone the tiddler to preserve it
			var newTiddler = new Tiddler(title);
			newTiddler.assign(tiddler.title, tiddler.text, tiddler.modifier,
				tiddler.modified, tiddler.tags, tiddler.created,
				merge({}, tiddler.fields), tiddler.creator);

			// Toggle remote status
			newTiddler.setRemote(!isRemote);

			if(!isRemote) {
				// Moving to remote storage (with the chosen groups, if any)
				var moveToRemote = function(groups) {
					var adaptor = new RemoteStorageAdaptor();
					adaptor.putTiddler(newTiddler, groups ? { groups: groups } : {}, null, function(context) {
						if(context.status) {
							store.addTiddler(newTiddler);
							story.refreshTiddler(title, null, true);
							var g = newTiddler.fields['remote.groups'];
							displayMessage("Tiddler moved to remote storage" + (g ? " (groups: " + g.split(',').join(', ') + ")" : ""));
						} else {
							displayMessage("Failed to move tiddler: " + context.statusText);
						}
					});
				};
				var rs = config.extensions.RemoteStorage;
				// Logged in and more than one possible group: ask which group(s) (step 07c)
				if(rs.authToken && (rs.isAdmin || rs.userGroups.length > 1)) {
					rs.groupOptions(function(options) {
						var preselected = rs.isAdmin ? [] : [rs.defaultGroup || options[0]];
						rs.chooseGroups(title, options, preselected, rs.isAdmin, function(groups) {
							if(groups) moveToRemote(groups);
						});
					});
				} else {
					moveToRemote(null);
				}
			} else {
				// Moving to local storage - first ensure we have the content
				if(tiddler.text === '[This tiddler is stored remotely]') {
					// Need to fetch content first
					var adaptor = new RemoteStorageAdaptor();
					adaptor.getTiddler(title, {}, null, function(context) {
						if(context.status && context.tiddler) {
							// Now we have the content, save locally and delete remote
							newTiddler.text = context.tiddler.text;
							newTiddler.setRemote(false);
							store.addTiddler(newTiddler);

							// Delete from remote
							adaptor.deleteTiddler(title, {}, null, function(deleteContext) {
								if(deleteContext.status) {
									story.refreshTiddler(title, null, true);
									displayMessage("Tiddler moved to local storage");
								} else {
									displayMessage("Warning: Failed to delete remote copy");
								}
							});
						} else {
							displayMessage("Failed to retrieve tiddler content");
						}
					});
				} else {
					// We already have the content
					var adaptor = new RemoteStorageAdaptor();
					adaptor.deleteTiddler(title, {}, null, function(context) {
						if(context.status) {
							store.addTiddler(newTiddler);
							story.refreshTiddler(title, null, true);
							displayMessage("Tiddler moved to local storage");
						} else {
							displayMessage("Failed to move tiddler: " + context.statusText);
						}
					});
				}
			}
		}

		return false;
	}
};

// Add command to toolbar arrays directly - this ensures it appears
config.commands.remoteStorage.isReadOnly = false;
config.commands.remoteStorage.hideReadOnly = false;

// Force add to toolbar configurations - CAREFULLY handle the > separator
jQuery(document).ready(function() {
	// Wait for TiddlyWiki to be fully loaded
	setTimeout(function() {
		// Update ToolbarCommands tiddler to place remoteStorage in the main toolbar area
		var toolbarTiddler = store.fetchTiddler("ToolbarCommands");
		if(toolbarTiddler) {
			var text = toolbarTiddler.text;
			var needsUpdate = false;


			// Handle ViewToolbar - move remoteStorage from after > to before >
			var viewLine = '';
			var otherLines = [];
			var lines = text.split('\n');

			for(var i = 0; i < lines.length; i++) {
				if(lines[i].indexOf('|ViewToolbar|') === 0) {
					viewLine = lines[i];
				} else {
					otherLines.push(lines[i]);
				}
			}

			if(viewLine) {
				// Parse the ViewToolbar line
				var match = viewLine.match(/\|ViewToolbar\|(.+)\|/);
				if(match) {
					var buttons = match[1];

					// Remove remoteStorage if it exists anywhere
					buttons = buttons.replace(/\s*remoteStorage\s*/g, ' ');

					// Split by > to separate main from more buttons
					if(buttons.indexOf('>') !== -1) {
						var parts = buttons.split('>');
						var mainButtons = parts[0].trim();
						var moreButtons = parts[1].trim();

						// Add remoteStorage to main buttons if not already there
						if(mainButtons.indexOf('remoteStorage') === -1) {
							mainButtons = mainButtons + ' remoteStorage';
							needsUpdate = true;
						}

						// Reconstruct the line
						viewLine = '|ViewToolbar|' + mainButtons + ' > ' + moreButtons + '|';
					} else {
						// No > separator, just add to the end
						if(buttons.indexOf('remoteStorage') === -1) {
							buttons = buttons.trim() + ' remoteStorage';
							viewLine = '|ViewToolbar|' + buttons + '|';
							needsUpdate = true;
						}
					}
				}
			}

			// Handle EditToolbar
			var editLine = '';
			var finalLines = [];

			for(var i = 0; i < otherLines.length; i++) {
				if(otherLines[i].indexOf('|EditToolbar|') === 0) {
					editLine = otherLines[i];
				} else {
					finalLines.push(otherLines[i]);
				}
			}

			if(editLine) {
				var match = editLine.match(/\|EditToolbar\|(.+)\|/);
				if(match) {
					var buttons = match[1];
					if(buttons.indexOf('remoteStorage') === -1) {
						buttons = buttons.trim() + ' remoteStorage';
						editLine = '|EditToolbar|' + buttons + '|';
						needsUpdate = true;
					}
				}
			}

			// Reconstruct the full text
			if(needsUpdate) {
				var newText = [];
				if(viewLine) newText.push(viewLine);
				if(editLine) newText.push(editLine);
				newText = newText.concat(finalLines);

				text = newText.join('\n');

				store.saveTiddler(toolbarTiddler.title, toolbarTiddler.title, text,
					toolbarTiddler.modifier, toolbarTiddler.modified, toolbarTiddler.tags, toolbarTiddler.fields);
				console.log("RemoteStorage: Updated ToolbarCommands tiddler");
			}
		} else {
			// Create ToolbarCommands tiddler with proper > separator
			var toolbarText = "|ViewToolbar|closeTiddler closeOthers +editTiddler remoteStorage > fields syncing permalink references jump|\n" +
							  "|EditToolbar|+saveTiddler -cancelTiddler deleteTiddler remoteStorage|";
			store.saveTiddler("ToolbarCommands", "ToolbarCommands", toolbarText,
				config.options.txtUserName, new Date(), [], {});
			console.log("RemoteStorage: Created ToolbarCommands tiddler");
		}

		// Also update the arrays directly as backup
		if(config.views.wikified.toolbar && config.views.wikified.toolbar.indexOf('remoteStorage') === -1) {
			// Add after editTiddler
			var editIndex = config.views.wikified.toolbar.indexOf('+editTiddler');
			if(editIndex !== -1) {
				config.views.wikified.toolbar.splice(editIndex + 1, 0, 'remoteStorage');
			} else {
				config.views.wikified.toolbar.push('remoteStorage');
			}
		}

		if(config.views.editor.toolbar && config.views.editor.toolbar.indexOf('remoteStorage') === -1) {
			var delIndex = config.views.editor.toolbar.indexOf('deleteTiddler');
			if(delIndex !== -1) {
				config.views.editor.toolbar.splice(delIndex + 1, 0, 'remoteStorage');
			} else {
				config.views.editor.toolbar.push('remoteStorage');
			}
		}

		// Refresh all currently displayed tiddlers to show the new button
		story.forEachTiddler(function(title, element) {
			story.refreshTiddler(title, null, true);
		});

		console.log("RemoteStorage: Toolbar buttons added to main area");
	}, 2000);
});

//--
//-- RemoteStorageAdaptor - Handles communication with remote server
//--
function RemoteStorageAdaptor() {
	this.host = config.extensions.RemoteStorage.serverUrl;
	this.apiKey = config.extensions.RemoteStorage.apiKey;
	return this;
}

RemoteStorageAdaptor.prototype = new AdaptorBase();
RemoteStorageAdaptor.prototype.type = 'remotestorage';

RemoteStorageAdaptor.serverType = 'remotestorage';
RemoteStorageAdaptor.serverLabel = 'Remote Storage';
RemoteStorageAdaptor.serverPrompt = 'Enter the URL of your remote storage server';

// Register the adaptor
config.adaptors.remotestorage = RemoteStorageAdaptor;

// API Methods
RemoteStorageAdaptor.prototype.getTiddlerList = function(context, userParams, callback) {
	context = this.setContext(context, userParams, callback);
	var url = this.host + '/api/tiddlers';

	$.ajax({
		url: url,
		type: 'GET',
		headers: config.extensions.RemoteStorage.getAuthHeaders(this.apiKey),
		success: function(data) {
			data = config.extensions.RemoteStorage.unwrap(data);
			context.tiddlers = data;
			context.status = true;

			// Update local remote tiddler list
			config.extensions.RemoteStorage.updateRemoteList(data);

			if(callback) callback(context, userParams);
		},
		error: function(xhr) {
			config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
			context.status = false;
			context.statusText = 'Error getting tiddler list: ' + config.extensions.RemoteStorage.errorText(xhr);
			if(callback) callback(context, userParams);
		}
	});
	return true;
};

RemoteStorageAdaptor.prototype.getTiddler = function(title, context, userParams, callback) {
	context = this.setContext(context, userParams, callback);
	var url = this.host + '/api/tiddlers/' + encodeURIComponent(title);

	// Check cache first
	var cached = config.extensions.RemoteStorage.getCachedTiddler(title);
	if(cached) {
		context.tiddler = cached;
		context.status = true;
		if(callback) callback(context, userParams);
		return true;
	}

	// Sync remote list before fetching individual tiddler
	var adaptor = this;
	this.getTiddlerList({}, null, function(listContext) {
		if(listContext.status) {
			// Now fetch the individual tiddler
			$.ajax({
				url: url,
				type: 'GET',
				headers: config.extensions.RemoteStorage.getAuthHeaders(adaptor.apiKey),
				success: function(data) {
					data = config.extensions.RemoteStorage.unwrap(data);
					var tiddler = new Tiddler(title);
					tiddler.assign(data.title, data.text, data.modifier,
						new Date(data.modified), data.tags, new Date(data.created),
						data.fields, data.creator);

					// Ensure remote flag is set; remember groups/owner from the server
					tiddler.fields['remote.storage'] = 'true';
					config.extensions.RemoteStorage.applyServerInfo(tiddler, data);

					// Cache the tiddler
					config.extensions.RemoteStorage.cacheTiddler(tiddler);

					context.tiddler = tiddler;
					context.status = true;
					if(callback) callback(context, userParams);
				},
				error: function(xhr) {
					config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
					context.status = false;
					context.statusText = 'Error getting tiddler: ' + config.extensions.RemoteStorage.errorText(xhr);
					if(callback) callback(context, userParams);
				}
			});
		} else {
			// If list sync failed, try to get the tiddler anyway
			$.ajax({
				url: url,
				type: 'GET',
				headers: config.extensions.RemoteStorage.getAuthHeaders(adaptor.apiKey),
				success: function(data) {
					data = config.extensions.RemoteStorage.unwrap(data);
					var tiddler = new Tiddler(title);
					tiddler.assign(data.title, data.text, data.modifier,
						new Date(data.modified), data.tags, new Date(data.created),
						data.fields, data.creator);

					tiddler.fields['remote.storage'] = 'true';
					config.extensions.RemoteStorage.applyServerInfo(tiddler, data);
					config.extensions.RemoteStorage.cacheTiddler(tiddler);

					context.tiddler = tiddler;
					context.status = true;
					if(callback) callback(context, userParams);
				},
				error: function(xhr) {
					config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
					context.status = false;
					context.statusText = 'Error getting tiddler: ' + config.extensions.RemoteStorage.errorText(xhr);
					if(callback) callback(context, userParams);
				}
			});
		}
	});

	return true;
};

RemoteStorageAdaptor.prototype.putTiddler = function(tiddler, context, userParams, callback) {
	context = this.setContext(context, userParams, callback);
	var url = this.host + '/api/tiddlers/' + encodeURIComponent(tiddler.title);

	// If offline, queue the change
	if(!config.extensions.RemoteStorage.isOnline) {
		config.extensions.RemoteStorage.queueChange('put', tiddler);
		context.status = true;
		context.statusText = 'Queued for sync when online';
		if(callback) callback(context, userParams);
		return true;
	}

	// Fields without the display-only copies of groups/owner (the server decides those)
	var fields = {};
	for(var f in tiddler.fields) {
		if(tiddler.fields.hasOwnProperty(f) && f !== 'remote.groups' && f !== 'remote.owner' && f !== 'remote.revision') {
			fields[f] = tiddler.fields[f];
		}
	}
	var data = {
		title: tiddler.title,
		text: tiddler.text,
		modifier: tiddler.modifier,
		modified: tiddler.modified,
		tags: tiddler.tags,
		created: tiddler.created,
		fields: fields,
		creator: tiddler.creator
	};
	// Groups chosen in the group picker (step 07c); otherwise the server decides
	if(context && Array.isArray(context.groups)) data.groups = context.groups;
	// The revision this text is based on: the server refuses the save (409) if someone else
	// saved in between, instead of silently overwriting their changes (step 10b)
	var baseRevision = tiddler.fields && parseInt(tiddler.fields['remote.revision'], 10);
	if(!(context && context.noRevision) && baseRevision > 0) data.revision = baseRevision;

	var adaptor = this;
	$.ajax({
		url: url,
		type: 'PUT',
		headers: config.extensions.RemoteStorage.getAuthHeaders(this.apiKey),
		data: JSON.stringify(data),
		contentType: 'application/json',
		success: function(response) {
			// Remember the groups/owner the server gave it
			var saved = config.extensions.RemoteStorage.unwrap(response);
			if(saved && saved.tiddler) config.extensions.RemoteStorage.applyServerInfo(tiddler, saved.tiddler);

			// Update cache
			config.extensions.RemoteStorage.cacheTiddler(tiddler);

			// Sync remote list after successful save - not in the middle of a rename: the old
			// title is still on the server until the DELETE that follows (1.15.1: it briefly came
			// back as "Found new remote tiddler"); that DELETE syncs the list afterwards
			if(!(context && context.noListSync)) {
				adaptor.getTiddlerList({}, null, function(listContext) {
					// List is automatically updated in getTiddlerList success handler
				});
			}

			context.status = true;
			if(callback) callback(context, userParams);
		},
		error: function(xhr) {
			config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
			context.status = false;
			context.statusText = 'Error saving tiddler: ' + config.extensions.RemoteStorage.errorText(xhr);
			if(xhr.status === 409) {
				try {
					var reply = JSON.parse(xhr.responseText);
					if(reply && reply.DATA && reply.DATA.conflict) context.conflict = reply.DATA;
				} catch(e) {}
			}
			if(callback) callback(context, userParams);
		}
	});
	return true;
};

RemoteStorageAdaptor.prototype.deleteTiddler = function(title, context, userParams, callback) {
	context = this.setContext(context, userParams, callback);
	var url = this.host + '/api/tiddlers/' + encodeURIComponent(title);

	// If offline, queue the change
	if(!config.extensions.RemoteStorage.isOnline) {
		config.extensions.RemoteStorage.queueChange('delete', { title: title });
		context.status = true;
		context.statusText = 'Queued for sync when online';
		if(callback) callback(context, userParams);
		return true;
	}

	var adaptor = this;
	$.ajax({
		url: url,
		type: 'DELETE',
		headers: config.extensions.RemoteStorage.getAuthHeaders(this.apiKey),
		success: function() {
			// Remove from cache
			config.extensions.RemoteStorage.removeCachedTiddler(title);

			// Sync remote list after successful delete
			adaptor.getTiddlerList({}, null, function(listContext) {
				// List is automatically updated in getTiddlerList success handler
			});

			context.status = true;
			if(callback) callback(context, userParams);
		},
		error: function(xhr) {
			config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
			context.status = false;
			context.statusText = 'Error deleting tiddler: ' + config.extensions.RemoteStorage.errorText(xhr);
			if(callback) callback(context, userParams);
		}
	});
	return true;
};

// NEW: Search remote tiddlers
RemoteStorageAdaptor.prototype.searchTiddlers = function(query, context, userParams, callback) {
	context = this.setContext(context, userParams, callback);
	var url = this.host + '/api/search?q=' + encodeURIComponent(query);

	$.ajax({
		url: url,
		type: 'GET',
		headers: config.extensions.RemoteStorage.getAuthHeaders(this.apiKey),
		success: function(data) {
			context.searchResults = config.extensions.RemoteStorage.unwrap(data);
			context.status = true;
			if(callback) callback(context, userParams);
		},
		error: function(xhr) {
			config.extensions.RemoteStorage.checkUnauthorized(xhr, url);
			context.status = false;
			context.statusText = 'Error searching remote tiddlers: ' + config.extensions.RemoteStorage.errorText(xhr);
			if(callback) callback(context, userParams);
		}
	});
	return true;
};

// Update remote tiddler list and sync with local store
config.extensions.RemoteStorage.updateRemoteList = function(remoteTiddlers) {
	if(!remoteTiddlers) return;

	var currentRemoteTitles = [];
	var remoteMap = {};

	// Build map of remote tiddlers
	for(var i = 0; i < remoteTiddlers.length; i++) {
		var remoteTiddler = remoteTiddlers[i];
		currentRemoteTitles.push(remoteTiddler.title);
		remoteMap[remoteTiddler.title] = remoteTiddler;
	}

	// Add new remote tiddlers as placeholders
	for(var title in remoteMap) {
		var remoteTiddler = remoteMap[title];
		var localTiddler = store.fetchTiddler(title);

		if(!localTiddler) {
			// Create placeholder for new remote tiddler
			var placeholder = new Tiddler(title);
			placeholder.assign(
				title,
				'[This tiddler is stored remotely]',
				remoteTiddler.modifier || 'RemoteStorage',
				new Date(remoteTiddler.modified || new Date()),
				remoteTiddler.tags || [],
				new Date(remoteTiddler.created || new Date()),
				{
					'remote.storage': 'true',
					'server.type': 'remotestorage',
					'server.host': this.serverUrl
				}
			);
			this.applyServerInfo(placeholder, remoteTiddler);
			store.addTiddler(placeholder);
			displayMessage("Found new remote tiddler: " + title);
		} else if(localTiddler.isRemote()) {
			// Keep groups/owner up to date (an owner or admin may have changed them). A
			// placeholder takes the new revision too; a loaded tiddler keeps the revision
			// its text belongs to, so a save based on old text is detected (step 10b).
			this.applyServerInfo(localTiddler, remoteTiddler,
				localTiddler.text !== '[This tiddler is stored remotely]');
		} else {
			// A LOCAL tiddler with the same title as a remote one: the wiki shows the local
			// one and the server's is hidden - say so once (step 10b)
			this.notifyOnce('clash:' + title, "There is a local tiddler '" + title + "' and a remote tiddler with " +
				"the same title on the server. This wiki shows the LOCAL one. Rename or delete the local " +
				"tiddler to see the server's version.");
		}
		if(localTiddler && localTiddler.isRemote() && localTiddler.text === '[This tiddler is stored remotely]') {
			// Update placeholder metadata if needed
			var needsUpdate = false;
			if(remoteTiddler.modified && localTiddler.modified.getTime() !== new Date(remoteTiddler.modified).getTime()) {
				localTiddler.modified = new Date(remoteTiddler.modified);
				needsUpdate = true;
			}
			if(remoteTiddler.modifier && localTiddler.modifier !== remoteTiddler.modifier) {
				localTiddler.modifier = remoteTiddler.modifier;
				needsUpdate = true;
			}
			if(needsUpdate) {
				store.addTiddler(localTiddler);
			}
		}
	}

	// Remove local placeholders for tiddlers that no longer exist remotely
	store.forEachTiddler(function(title, tiddler) {
		if(tiddler.isRemote() &&
		   tiddler.text === '[This tiddler is stored remotely]' &&
		   currentRemoteTitles.indexOf(title) === -1) {
			// This remote tiddler no longer exists on server (or is no longer visible to us).
			// Remove the placeholder locally ONLY: store.deleteTiddler is overridden below and
			// would also send a DELETE to the server for remote tiddlers.
			originalDeleteTiddler.call(store, title);
			displayMessage("Remote tiddler no longer available: " + title + " (deleted on the server, or you no longer have access)");
		}
	});

	this.lastSyncTime = new Date().getTime();

	// Refresh the story to update any displayed tiddlers
	story.forEachTiddler(function(title, element) {
		story.refreshTiddler(title, null, true);
	});
};

// Sync remote list (can be called independently)
config.extensions.RemoteStorage.syncRemoteList = function() {
	if(!this.serverUrl || !this.isOnline) return;

	var adaptor = new RemoteStorageAdaptor();
	adaptor.getTiddlerList({}, null, function(context) {
		if(context.status) {
			// updateRemoteList is called automatically in getTiddlerList
			displayMessage("Remote tiddler list synchronized");
		} else {
			displayMessage("Failed to sync remote list: " + context.statusText);
		}
	});
};

// Cache management
config.extensions.RemoteStorage.cacheTiddler = function(tiddler) {
	this.cache[tiddler.title] = {
		tiddler: tiddler,
		timestamp: new Date().getTime()
	};
};

config.extensions.RemoteStorage.getCachedTiddler = function(title) {
	var cached = this.cache[title];
	if(cached) {
		var age = new Date().getTime() - cached.timestamp;
		if(age < this.cacheTimeout) {
			return cached.tiddler;
		}
		delete this.cache[title];
	}
	return null;
};

config.extensions.RemoteStorage.removeCachedTiddler = function(title) {
	delete this.cache[title];
};

// Queue management for offline changes
config.extensions.RemoteStorage.queueChange = function(operation, data) {
	var key = data.title || data;
	this.pendingChanges[key] = {
		operation: operation,
		data: data,
		timestamp: new Date().getTime()
	};
	// Save to localStorage for persistence
	if(window.localStorage) {
		localStorage.setItem('RemoteStorage.pendingChanges', JSON.stringify(this.pendingChanges));
	}
};

config.extensions.RemoteStorage.syncPendingChanges = function() {
	if(!this.isOnline) return;

	var rs = this;
	var adaptor = new RemoteStorageAdaptor();
	// Each answer removes ITS OWN entry and saves the queue at once (step 10b: before, all
	// answers shared one loop variable and the queue was saved before any answer came)
	var done = function(key) {
		delete rs.pendingChanges[key];
		if(window.localStorage) {
			localStorage.setItem('RemoteStorage.pendingChanges', JSON.stringify(rs.pendingChanges));
		}
	};
	Object.keys(this.pendingChanges).forEach(function(key) {
		var change = rs.pendingChanges[key];
		if(change.operation === 'put') {
			adaptor.putTiddler(change.data, {}, null, function(context) {
				if(context.status) {
					done(key);
				} else if(context.conflict) {
					// Changed on the server while offline: keep both versions
					done(key);
					rs.handleConflict(change.data, context.conflict);
				}
			});
		} else if(change.operation === 'delete') {
			adaptor.deleteTiddler(change.data.title, {}, null, function(context) {
				if(context.status) done(key);
			});
		}
	});
};

// Load pending changes from localStorage on startup
if(window.localStorage) {
	var pending = localStorage.getItem('RemoteStorage.pendingChanges');
	if(pending) {
		try {
			config.extensions.RemoteStorage.pendingChanges = JSON.parse(pending);
		} catch(e) {}
	}
}

//--
//-- Tiddler extensions - Add remote storage field
//--
Tiddler.prototype.isRemote = function() {
	return this.fields['remote.storage'] === 'true';
};

Tiddler.prototype.setRemote = function(isRemote) {
	if(isRemote) {
		this.fields['remote.storage'] = 'true';
		this.fields['server.type'] = 'remotestorage';
		this.fields['server.host'] = config.extensions.RemoteStorage.serverUrl;
	} else {
		delete this.fields['remote.storage'];
		delete this.fields['server.type'];
		delete this.fields['server.host'];
		delete this.fields['remote.groups'];
		delete this.fields['remote.owner'];
	}
};

//--
//-- Override store.saveTiddler to handle remote tiddlers
//--
var originalSaveTiddler = store.saveTiddler;
store.saveTiddler = function(title, newTitle, newBody, modifier, modified, tags, fields, clearChangeCount, created, creator) {
	// TiddlyWiki 2.10 also accepts a Tiddler object as the first argument
	var oldTitle = (title instanceof Tiddler) ? title.title : title;

	// Get the existing tiddler to check if it's remote
	var existingTiddler = store.fetchTiddler(oldTitle);
	var wasRemote = existingTiddler && existingTiddler.isRemote();

	// Sign the edit with the login name, whatever the username option says now. Only a
	// signature of "the current user" is replaced: saves that keep another name on purpose
	// (e.g. an updated system tiddler keeping its modifier) stay as they are.
	var args = Array.prototype.slice.call(arguments);
	config.extensions.RemoteStorage.signSaveArguments(args);

	// Call the original saveTiddler to update the local store.
	// TiddlyWiki's saveTiddler calls this.deleteTiddler(title) to replace the old version.
	// That is a local replace, not a delete: the flag stops our deleteTiddler hook
	// from sending DELETE to the server (it used to send DELETE + PUT on every edit).
	var result;
	config.extensions.RemoteStorage.savingTiddler = true;
	try {
		result = originalSaveTiddler.apply(this, args);
	} finally {
		config.extensions.RemoteStorage.savingTiddler = false;
	}

	// Get the newly saved tiddler
	var finalTitle = newTitle || oldTitle;
	var newTiddler = store.fetchTiddler(finalTitle);

	// Renamed remote tiddler: the old title must go from the server, but only
	// AFTER the new title is safely stored there
	var renamedFrom = (wasRemote && finalTitle !== oldTitle) ? oldTitle : null;

	// If it's a remote tiddler, sync to server and don't mark as dirty
	if(newTiddler && newTiddler.isRemote()) {
		// Save to remote server
		var adaptor = new RemoteStorageAdaptor();
		// A renamed tiddler is new under its new title: ask for the groups it had (the server
		// keeps those the user may choose); no revision, it is a new tiddler there (step 10b)
		var putContext = renamedFrom ? { groups: config.extensions.RemoteStorage.groupsOf(existingTiddler), noRevision: true, noListSync: true } : {};
		if(renamedFrom && !putContext.groups.length) delete putContext.groups;
		adaptor.putTiddler(newTiddler, putContext, null, function(context) {
			if(!context.status && context.conflict) {
				config.extensions.RemoteStorage.handleConflict(newTiddler, context.conflict);
				return;
			}
			if(context.status) {
				// Clear the dirty flag since we've saved to remote
				store.setDirty(false);
				displayMessage("Remote tiddler '" + newTiddler.title + "' saved to server");
				if(renamedFrom) {
					adaptor.deleteTiddler(renamedFrom, {}, null, function(deleteContext) {
						if(!deleteContext.status) {
							displayMessage("Renamed, but the old title '" + renamedFrom +
								"' could not be removed from the server: " + deleteContext.statusText);
						}
					});
				}
			} else {
				displayMessage("Failed to save remote tiddler: " + context.statusText);
				if(renamedFrom) {
					displayMessage("The server still has it under the old title '" + renamedFrom + "'");
				}
			}
		});

		// If this was originally a remote tiddler, clear dirty immediately
		// since the content is going to the server, not the HTML file
		if(wasRemote) {
			store.setDirty(false);
		}
	} else if(wasRemote) {
		// Was remote, is no longer marked remote after this save (unusual, e.g. its
		// fields were removed by hand). The old behaviour deleted the server copy here
		// by accident; keep it on the server instead, so nothing is lost.
		console.warn("RemoteStorage: '" + oldTitle + "' is no longer marked remote; server copy kept");
	}

	return result;
};

//--
//-- Override store.deleteTiddler to handle remote tiddlers
//--
var originalDeleteTiddler = store.deleteTiddler;
store.deleteTiddler = function(title) {
	var tiddler = store.fetchTiddler(title);

	// Only the owner or an administrator may delete a remote tiddler (step 07c):
	// say so and keep it, instead of removing it here while the server refuses
	if(tiddler && tiddler.isRemote() && !config.extensions.RemoteStorage.savingTiddler) {
		var blocked = config.extensions.RemoteStorage.deleteBlockedReason(tiddler);
		if(blocked) {
			displayMessage(blocked);
			return;
		}
	}

	// If it's a remote tiddler, delete from server - unless TiddlyWiki is only
	// replacing the old version during a save (see store.saveTiddler above)
	if(tiddler && tiddler.isRemote() && !config.extensions.RemoteStorage.savingTiddler) {
		var adaptor = new RemoteStorageAdaptor();
		adaptor.deleteTiddler(title, {}, null, function(context) {
			if(context.status) {
				displayMessage("Remote tiddler '" + title + "' deleted from server");
			} else {
				displayMessage("Failed to delete remote tiddler: " + context.statusText);
			}
		});
	}

	// Call the original deleteTiddler
	return originalDeleteTiddler.apply(this, arguments);
};

//--
//-- Override story.displayTiddler for lazy loading
//--
var originalDisplayTiddler = story.displayTiddler;
story.displayTiddler = function(srcElement, tiddler, template, animate, slowly) {
	var title = tiddler instanceof Tiddler ? tiddler.title : tiddler;
	var t = store.fetchTiddler(title);

	// If it's a remote tiddler placeholder, fetch the real content
	if(t && t.isRemote() && t.text === '[This tiddler is stored remotely]') {
		// Show loading message
		displayMessage("Loading remote tiddler: " + title);

		// Fetch from server (this will also sync the remote list)
		var adaptor = new RemoteStorageAdaptor();
		adaptor.getTiddler(title, {}, null, function(context) {
			if(context.status && context.tiddler) {
				// Preserve the remote flag
				context.tiddler.setRemote(true);
				store.addTiddler(context.tiddler);
				// Display the tiddler
				originalDisplayTiddler.call(story, srcElement, context.tiddler, template, animate, slowly);
			} else {
				displayMessage("Failed to load remote tiddler: " + title);
			}
		});

		// Don't display the placeholder
		return null;
	}

	// Normal display for non-remote or already-loaded tiddlers
	return originalDisplayTiddler.apply(this, arguments);
};

//--
//-- Override store.search to include remote results
//-- This works with any search interface (original, SearchOptionsPlugin, etc.)
//-- Uses synchronous waiting with timeout for remote results
//--
var originalStoreSearch = TiddlyWiki.prototype.search;
TiddlyWiki.prototype.search = function(searchRegExp, sortField, excludeTag, match) {
	// Get local results first using original search
	var localResults = originalStoreSearch.call(this, searchRegExp, sortField, excludeTag, match);

	// If remote search is enabled and we have a server, also search remotely
	if(config.extensions.RemoteStorage.searchRemote &&
	   config.extensions.RemoteStorage.serverUrl &&
	   config.extensions.RemoteStorage.isOnline) {

		try {
			// Convert RegExp to string for server search
			var query = searchRegExp.source;
			var url = config.extensions.RemoteStorage.serverUrl + '/api/search?q=' + encodeURIComponent(query);

			// Make synchronous XMLHttpRequest
			var xhr = new XMLHttpRequest();
			xhr.open('GET', url, false); // false = synchronous
			var authHeaders = config.extensions.RemoteStorage.getAuthHeaders(config.extensions.RemoteStorage.apiKey);
			for(var headerName in authHeaders) {
				xhr.setRequestHeader(headerName, authHeaders[headerName]);
			}
			xhr.send();

			if(xhr.status === 200) {
				var searchResults = config.extensions.RemoteStorage.unwrap(JSON.parse(xhr.responseText));

				if(searchResults.length > 0) {
					// Process remote search results
					var remoteResults = [];
					var localTitles = localResults.map(function(t) { return t.title; });

					for(var i = 0; i < searchResults.length; i++) {
						var result = searchResults[i];

						// Skip if already in local results
						if(localTitles.indexOf(result.title) !== -1) {
							continue;
						}

						var tiddler = store.fetchTiddler(result.title);

						if(tiddler) {
							// Server already confirmed this tiddler matches the search, so include it
							remoteResults.push(tiddler);
						} else {
							// Create placeholder for missing remote tiddler
							var placeholder = new Tiddler(result.title, '[This tiddler is stored remotely]',
								config.options.txtUserName, new Date(), result.tags || [], new Date());
							placeholder.setRemote(true);
							store.addTiddler(placeholder);
							remoteResults.push(placeholder);
						}
					}

					if(remoteResults.length > 0) {
						// Combine local and remote results
						var combinedResults = localResults.concat(remoteResults);

						// Sort combined results if needed
						if(sortField) {
							combinedResults.sort(function(a, b) {
								return a[sortField] < b[sortField] ? -1 : (a[sortField] == b[sortField] ? 0 : +1)
							});
						}

						return combinedResults;
					}
				}
			} else if(!config.extensions.RemoteStorage.checkUnauthorized(xhr, url)) {
				// (a 401 is reported once by checkUnauthorized, not on every keystroke)
				displayMessage("Remote search failed (HTTP " + xhr.status + ")");
			}
		} catch(e) {
			displayMessage("Remote search error: " + e.message);
		}
	}

	// Return local results (either no remote search or no remote results)
	return localResults;
};


//--
//-- Override TiddlyWiki save mechanism
//--
var originalAllTiddlersAsHtml = store.allTiddlersAsHtml;
store.allTiddlersAsHtml = function() {
	var original = originalAllTiddlersAsHtml.apply(this, arguments);

	// Filter out remote tiddlers but include a placeholder
	var lines = original.split('\n');
	var result = [];
	var inRemoteTiddler = false;
	var currentTiddler = null;

	for(var i = 0; i < lines.length; i++) {
		var line = lines[i];

		// Check for tiddler start
		var titleMatch = line.match(/<div title="([^"]+)"/);
		if(titleMatch) {
			currentTiddler = store.fetchTiddler(titleMatch[1]);
			if(currentTiddler && currentTiddler.isRemote()) {
				inRemoteTiddler = true;
				// Add a placeholder for the remote tiddler
				result.push('<div title="' + titleMatch[1] + '" modifier="RemoteStorage" created="' +
					currentTiddler.created.convertToYYYYMMDDHHMM() + '" modified="' +
					currentTiddler.modified.convertToYYYYMMDDHHMM() + '" remote.storage="true" ' +
					'server.type="remotestorage" server.host="' + config.extensions.RemoteStorage.serverUrl + '">' +
					'<pre>[This tiddler is stored remotely]</pre></div>');
				continue;
			}
		}

		// Check for tiddler end
		if(line.indexOf('</div>') !== -1 && inRemoteTiddler) {
			inRemoteTiddler = false;
			continue;
		}

		// Skip lines inside remote tiddlers
		if(!inRemoteTiddler) {
			result.push(line);
		}
	}

	return result.join('\n');
};

//--
//-- Override TiddlyWiki load mechanism
//--
var originalLoadFromDiv = store.loadFromDiv;
store.loadFromDiv = function(src, idPrefix, noUpdate) {
	originalLoadFromDiv.apply(this, arguments);

	// After loading, sync remote list to get any new remote tiddlers
	if(config.extensions.RemoteStorage.autoSync) {
		config.extensions.RemoteStorage.syncRemoteList();
	}
};

// Sync remote tiddlers (for non-lazy loading)
config.extensions.RemoteStorage.syncRemoteTiddlers = function() {
	store.forEachTiddler(function(title, tiddler) {
		if(tiddler.isRemote() && tiddler.text === '[This tiddler is stored remotely]') {
			// Fetch the real content from remote server
			var adaptor = new RemoteStorageAdaptor();
			adaptor.getTiddler(title, {}, null, function(context) {
				if(context.status && context.tiddler) {
					// Preserve the remote flag
					context.tiddler.setRemote(true);
					store.addTiddler(context.tiddler);
					story.refreshTiddler(title, null, true);
				}
			});
		}
	});
};

// Modify toolbar creation to check remote status
// TiddlyWiki's "delete" command: refuse BEFORE asking and closing, when only the owner or an
// administrator may delete this remote tiddler (step 10b - before, it was refused but the
// tiddler was closed anyway, which looked like a delete)
if(config.commands.deleteTiddler && config.commands.deleteTiddler.handler) {
	var originalDeleteCommand = config.commands.deleteTiddler.handler;
	config.commands.deleteTiddler.handler = function(event, src, title) {
		var t = store.fetchTiddler(title);
		var blocked = (t && t.isRemote()) ? config.extensions.RemoteStorage.deleteBlockedReason(t) : null;
		if(blocked) {
			displayMessage(blocked);
			return false;
		}
		return originalDeleteCommand.apply(this, arguments);
	};
}

// TiddlyWiki 2.10 draws toolbar buttons with createCommand (not invokeCommand), so the
// "remote ✓" style was never shown there (step 10b)
if(typeof config.macros.toolbar.createCommand === 'function') {
	var originalCreateCommand = config.macros.toolbar.createCommand;
	config.macros.toolbar.createCommand = function(place, commandName, tiddler, className) {
		var before = place ? place.lastChild : null;
		var result = originalCreateCommand.apply(this, arguments);
		if(commandName === 'remoteStorage' && tiddler && typeof tiddler.isRemote === 'function' && tiddler.isRemote()) {
			var btn = place ? place.lastChild : null;
			if(btn && btn !== before) {
				jQuery(btn).addClass('remoteStorage remoteActive').text(config.commands.remoteStorage.text + ' \u2713');
				btn.setAttribute('title', 'This tiddler is stored remotely');
			}
		}
		return result;
	};
}

var originalInvokeCommand = config.macros.toolbar.invokeCommand;
config.macros.toolbar.invokeCommand = function(place, title, subTitle, className, params) {
	var tiddler = store.fetchTiddler(title);

	// Special handling for remoteStorage command
	if(className === 'remoteStorage' && tiddler && tiddler.isRemote()) {
		// Create button with special styling
		var btn = createTiddlyButton(place,
			config.commands.remoteStorage.text + " ✓",
			"This tiddler is stored remotely",
			config.commands.remoteStorage.handler,
			className + ' remoteActive');
		btn.setAttribute('commandName', className);
		btn.setAttribute('tiddler', title);
		return btn;
	}

	return originalInvokeCommand.apply(this, arguments);
};

//--
//-- Add CSS for remote storage indicators
//--
config.shadowTiddlers.StyleSheetRemoteStorage =
"/*{{{*/\n" +
".toolbar .remoteStorage { color: #666; }\n" +
".toolbar .remoteStorage.remoteActive { \n" +
"  color: #0a84ff !important;\n" +
"  font-weight: bold;\n" +
"  background: linear-gradient(135deg, #e3f2fd 0%, #bbdefb 100%);\n" +
"  padding: 1px 4px;\n" +
"  border-radius: 3px;\n" +
"  border: 1px solid #0a84ff;\n" +
"}\n" +
".toolbar .remoteStorage:hover { \n" +
"  background: #f0f0f0;\n" +
"  text-decoration: none;\n" +
"}\n" +
".tiddler.remoteIndication {\n" +
"  border-left: 3px solid #0a84ff;\n" +
"}\n" +
".remoteGroupDialog {\n" +
"  position: fixed; top: 20%; left: 50%; transform: translateX(-50%);\n" +
"  z-index: 1000; min-width: 18em; padding: 1em 1.5em;\n" +
"  background: #fff; color: #000; border: 2px solid #0a84ff; border-radius: 6px;\n" +
"  box-shadow: 0 6px 24px rgba(0,0,0,0.3);\n" +
"}\n" +
".remoteGroupDialog h3 { margin-top: 0; }\n" +
".remoteGroupDialog .remoteGroupHint { font-size: 0.9em; color: #555; margin-bottom: 0.6em; }\n" +
".remoteGroupDialog .remoteGroupRow { margin: 0.2em 0; }\n" +
".remoteGroupDialog .button { margin: 0.8em 1em 0 0; }\n" +
".remoteStorageMyAccess .remoteGroupsLabel { color: #555; }\n" +
".remoteStorageMyAccess .remoteListHeading { margin-top: 0.6em; font-weight: bold; }\n" +
".remoteStorageCompanyGroups .remoteGroupName { font-weight: bold; }\n" +
".remoteStorageCompanyGroups .remoteGroupsLabel { color: #555; }\n" +
".remoteStorageCompanyGroups .remoteGroupPending { color: #0a84ff; }\n" +
"/*}}}*/";

store.addNotification("StyleSheetRemoteStorage", refreshStyles);

// Mark tiddlers with remote indication
var originalRefreshTiddler = story.refreshTiddler;
story.refreshTiddler = function(title, template, force, customFields, defaultText) {
	var result = originalRefreshTiddler.apply(this, arguments);

	// Add visual indication for remote tiddlers
	var tiddlerElem = story.getTiddler(title);
	if(tiddlerElem) {
		var tiddler = store.fetchTiddler(title);
		if(tiddler && tiddler.isRemote()) {
			jQuery(tiddlerElem).addClass('remoteIndication');
		} else {
			jQuery(tiddlerElem).removeClass('remoteIndication');
		}
	}

	return result;
};

//--
//-- Views: the settings panel and the Account / My access / Company groups sections (step 08d)
//--
//-- Each section is also a macro that can be placed in any tiddler:
//--     <<remoteLogin>>  <<remoteMyAccess>>  <<remoteCompanyGroups>>
//-- The backstage panel <<remoteStorage>> draws the same three sections, so it looks as before.
//-- Every drawn section is a "view": a div with the class remoteStorageView. After a login,
//-- logout or other change, refreshViews() redraws every view on the page in its place.
//--

// Macro name -> CSS class of its view (the classes the sections had before step 08d)
config.extensions.RemoteStorage.VIEWS = {
	remoteStorage: 'remoteStorageConfig',
	remoteLogin: 'remoteStorageAccount',
	remoteMyAccess: 'remoteStorageMyAccess',
	remoteCompanyGroups: 'remoteStorageCompanyGroups'
};

// Draw view "name" into place. opts.backstage = drawn inside the backstage panel
// (behaves exactly as before step 08d). Returns the view's div.
config.extensions.RemoteStorage.drawView = function(place, name, opts) {
	var view = createTiddlyElement(place, 'div', null, 'remoteStorageView ' + this.VIEWS[name]);
	view.remoteViewName = name;
	view.remoteViewOpts = opts || {};
	config.macros[name].draw(view, view.remoteViewOpts);
	return view;
};

// Redraw one view in the same place (the new one goes where the old one was)
config.extensions.RemoteStorage.redrawView = function(view) {
	var parent = view.parentNode;
	if(!parent) return;
	var holder = document.createElement('div');
	var fresh = this.drawView(holder, view.remoteViewName, view.remoteViewOpts);
	parent.insertBefore(fresh, view);
	jQuery(view).remove();
};

// Redraw every view on the page. A view inside another view (the sections inside the
// backstage panel) is redrawn together with the outer one.
config.extensions.RemoteStorage.refreshViews = function() {
	if(!document.getElementsByClassName) return;
	var found = document.getElementsByClassName('remoteStorageView');
	var views = [], i;
	for(i = 0; i < found.length; i++) views.push(found[i]);
	for(i = 0; i < views.length; i++) {
		var inside = false;
		for(var p = views[i].parentNode; p; p = p.parentNode) {
			if(p.remoteViewName) { inside = true; break; }
		}
		if(!inside) this.redrawView(views[i]);
	}
};

// How the configured server logs users in, as far as known without asking:
// 'none' (no Server URL), 'users', 'apikey' or 'unknown' (not asked yet / no answer)
config.extensions.RemoteStorage.knownServerMode = function() {
	if(!this.serverUrl) return 'none';
	var info = this.serverInfo;
	return (info && info.url === this.serverUrl) ? info.authMode : 'unknown';
};

// Ask GET /health once per Server URL whether the server has user logins. Only an
// API-key server changes what the views show (no login form, no hints), so only then
// are the views redrawn. An unreachable server keeps 'unknown' (views show the login form).
config.extensions.RemoteStorage.checkServerMode = function() {
	var rs = this;
	if(!rs.serverUrl || (rs.serverInfo && rs.serverInfo.url === rs.serverUrl)) return;
	var url = rs.serverUrl;
	rs.serverInfo = { url: url, authMode: 'unknown' };
	$.ajax({
		url: url + '/health',
		type: 'GET',
		success: function(data) {
			data = rs.unwrap(data);
			if(!data || data.status !== 'ok' || !rs.serverInfo || rs.serverInfo.url !== url) return;
			// access-server tells its mode; older servers (no authMode) only know API keys
			rs.serverInfo.authMode = data.authMode === 'users' ? 'users' : 'apikey';
			if(rs.serverInfo.authMode === 'apikey') rs.refreshViews();
		}
	});
};

// Shared handler of the three section macros: draw, then learn the server's login mode
// (only needed while logged out, to hide the login form on API-key servers)
config.extensions.RemoteStorage.sectionMacroHandler = function(place, macroName) {
	this.drawView(place, macroName, {});
	if(!this.authToken) this.checkServerMode();
};

//-- <<remoteLogin>>: log in / log out
config.macros.remoteLogin = {
	handler: function(place, macroName) {
		config.extensions.RemoteStorage.sectionMacroHandler(place, 'remoteLogin');
	},
	draw: function(view, opts) {
		var rs = config.extensions.RemoteStorage;
		createTiddlyElement(view, 'h4', null, null, 'Account');
		if(rs.authToken) {
			var who = 'Logged in as ' + (rs.username || '(unknown)');
			if(rs.userGroups && rs.userGroups.length) who += ' - groups: ' + rs.userGroups.join(', ');
			if(rs.isAdmin) who += ' - administrator';
			createTiddlyElement(view, 'div', null, null, who);
			createTiddlyButton(view, 'Log out', 'Log out and remove remote tiddlers from this browser', function() {
				if(rs.logout()) rs.refreshViews();
				return false;
			});
			// Change your own password (step 10b)
			if(!rs.showPasswordForm) {
				createTiddlyElement(view, 'span', null, null, ' ');
				createTiddlyButton(view, 'Change password', 'Change your own password', function() {
					rs.showPasswordForm = true;
					rs.refreshViews();
					return false;
				});
				return;
			}
			var pwBox = createTiddlyElement(view, 'div', null, 'remotePasswordForm');
			var pwInput = function(label) {
				createTiddlyElement(pwBox, 'label', null, null, label);
				var i = createTiddlyElement(pwBox, 'input', null, null);
				i.type = 'password';
				i.style.width = '150px';
				createTiddlyElement(pwBox, 'br');
				return i;
			};
			var curInput = pwInput('Current password: ');
			var newInput = pwInput('New password: ');
			var againInput = pwInput('New password again: ');
			createTiddlyButton(pwBox, 'Save new password', 'Change your password', function() {
				if(newInput.value !== againInput.value) {
					displayMessage('The two new passwords are not the same.');
					return false;
				}
				rs.changePassword(curInput.value, newInput.value, function(ok, message) {
					curInput.value = newInput.value = againInput.value = '';
					if(ok) {
						rs.showPasswordForm = false;
						displayMessage('Password changed. Your logins in other browsers have ended.');
						rs.refreshViews();
					} else {
						displayMessage('Password not changed: ' + message);
					}
				});
				return false;
			});
			createTiddlyElement(pwBox, 'span', null, null, ' ');
			createTiddlyButton(pwBox, 'Cancel', 'Do not change the password', function() {
				rs.showPasswordForm = false;
				rs.refreshViews();
				return false;
			});
			return;
		}
		if(opts.backstage) {
			createTiddlyElement(view, 'div', null, null,
				'Only for servers with user accounts. Servers that use an API key need no login.');
		} else {
			var mode = rs.knownServerMode();
			if(mode === 'none') {
				createTiddlyElement(view, 'div', null, null,
					'Remote storage is not set up in this wiki yet: backstage -> remote storage -> Server URL.');
				return;
			}
			if(mode === 'apikey') {
				createTiddlyElement(view, 'div', null, null, "This wiki's server uses an API key: no login is needed.");
				return;
			}
			createTiddlyElement(view, 'div', null, null, 'Log in to see the remote tiddlers of your groups.');
		}
		createTiddlyElement(view, 'label', null, null, 'Username: ');
		var userInput = createTiddlyElement(view, 'input', null, null);
		userInput.type = 'text';
		userInput.style.width = '150px';
		createTiddlyElement(view, 'label', null, null, ' Password: ');
		var passInput = createTiddlyElement(view, 'input', null, null);
		passInput.type = 'password';
		passInput.style.width = '150px';
		createTiddlyElement(view, 'br');
		var doLogin = function() {
			displayMessage('Logging in...');
			rs.login(userInput.value, passInput.value, function(ok, message) {
				passInput.value = '';
				if(ok) {
					displayMessage('Logged in as ' + rs.username);
					rs.refreshViews();
				} else {
					displayMessage('Login failed: ' + message);
				}
			});
			return false;
		};
		createTiddlyButton(view, 'Log in', 'Log in to the remote server', doLogin);
		// Enter in the password box logs in
		passInput.onkeydown = function(e) {
			e = e || window.event;
			if(e.keyCode === 13) return doLogin();
		};
	}
};

// Logged out: the backstage shows nothing (as before); a macro in a tiddler shows a hint,
// except when there is no server or it uses an API key (the login view explains that)
config.extensions.RemoteStorage.loggedOutHint = function(view, opts, heading, hint) {
	if(opts.backstage) return;
	var mode = this.knownServerMode();
	if(mode === 'none' || mode === 'apikey') return;
	createTiddlyElement(view, 'h4', null, null, heading);
	createTiddlyElement(view, 'div', null, null, hint);
};

//-- <<remoteMyAccess>>: my groups, tiddlers I own (with "change groups"), tiddlers I can open
config.macros.remoteMyAccess = {
	handler: function(place, macroName) {
		config.extensions.RemoteStorage.sectionMacroHandler(place, 'remoteMyAccess');
	},
	draw: function(mine, opts) {
		var rs = config.extensions.RemoteStorage;
		if(!rs.authToken) {
			rs.loggedOutHint(mine, opts, 'My access', 'Log in to see your groups and the tiddlers you can access.');
			return;
		}
		createTiddlyElement(mine, 'h4', null, null, 'My access');
		createTiddlyButton(mine, rs.myAccess ? 'Refresh' : 'Show my access', 'Ask the server what I can access', function() {
			rs.loadMyAccess(function(ok, message) {
				if(ok) rs.refreshViews();
				else displayMessage('My access: ' + message);
			});
			return false;
		});
		var a = rs.myAccess;
		if(!a) return;
		createTiddlyElement(mine, 'div', null, null, 'My groups: ' +
			(a.groups.length ? a.groups.join(', ') : '(none)') +
			(a.defaultGroup ? ' - default: ' + a.defaultGroup : '') +
			(a.isAdmin ? ' - administrator (can access everything)' : ''));

		createTiddlyElement(mine, 'div', null, 'remoteListHeading', 'Tiddlers I own (' + a.owned.length + '):');
		var ownedList = createTiddlyElement(mine, 'ul');
		for(var o = 0; o < a.owned.length; o++) {
			(function(item) {
				var li = createTiddlyElement(ownedList, 'li');
				createTiddlyLink(li, item.title, true);
				createTiddlyElement(li, 'span', null, 'remoteGroupsLabel',
					' [' + (item.groups.length ? item.groups.join(', ') : 'administrators only') + '] ');
				createTiddlyButton(li, 'change groups', 'Choose which of your groups can see it', function() {
					rs.groupOptions(function(options) {
						rs.chooseGroups(item.title, options, item.groups, rs.isAdmin, function(groups) {
							if(!groups) return;
							rs.setTiddlerGroups(item.title, groups, function(ok, result) {
								if(!ok) {
									displayMessage('Could not change groups: ' + result);
									return;
								}
								displayMessage("Groups of '" + item.title + "': " +
									(result.length ? result.join(', ') : 'administrators only'));
								rs.loadMyAccess(function() { rs.refreshViews(); });
							});
						});
					});
					return false;
				});
			})(a.owned[o]);
		}

		createTiddlyElement(mine, 'div', null, 'remoteListHeading', 'Tiddlers I can access (' + a.accessible.length + '):');
		var accessList = createTiddlyElement(mine, 'ul');
		for(var c = 0; c < a.accessible.length; c++) {
			var entry = a.accessible[c];
			var row = createTiddlyElement(accessList, 'li');
			createTiddlyLink(row, entry.title, true);
			createTiddlyElement(row, 'span', null, 'remoteGroupsLabel',
				' [' + (entry.groups.length ? entry.groups.join(', ') : 'administrators only') + ']' +
				' - owner: ' + (entry.owner || '(none)'));
		}
	}
};

//-- <<remoteCompanyGroups>>: public groups I can ask to join, my waiting requests (step 08c)
config.macros.remoteCompanyGroups = {
	handler: function(place, macroName) {
		config.extensions.RemoteStorage.sectionMacroHandler(place, 'remoteCompanyGroups');
	},
	draw: function(cg, opts) {
		var rs = config.extensions.RemoteStorage;
		if(!rs.authToken) {
			rs.loggedOutHint(cg, opts, 'Company groups', 'Log in to see the company groups you can ask to join.');
			return;
		}
		createTiddlyElement(cg, 'h4', null, null, 'Company groups');
		if(rs.isAdmin) {
			createTiddlyElement(cg, 'div', null, null, 'Administrators can access every group. ' +
				'Groups and join requests are managed in the admin panel: ' + rs.serverUrl + '/admin/');
			return;
		}
		createTiddlyButton(cg, rs.companyGroups ? 'Refresh groups' : 'Show company groups',
			'See the groups you can ask to join', function() {
			rs.loadCompanyGroups(function(ok, message) {
				if(ok) rs.refreshViews();
				else displayMessage('Company groups: ' + message);
			});
			return false;
		});
		var cgi = rs.companyGroups;
		if(!cgi) return;
		if(!cgi.groups.length) {
			createTiddlyElement(cg, 'div', null, null, 'No groups are open for requests at the moment.');
		}
		var groupList = createTiddlyElement(cg, 'ul');
		for(var gi = 0; gi < cgi.groups.length; gi++) {
			(function(g) {
				var li = createTiddlyElement(groupList, 'li');
				createTiddlyElement(li, 'span', null, 'remoteGroupName', g.name);
				if(g.description) createTiddlyElement(li, 'span', null, 'remoteGroupsLabel', ' - ' + g.description);
				if(g.member) {
					createTiddlyElement(li, 'span', null, 'remoteGroupsLabel',
						g.visibility === 'private' ? ' (member - private group)' : ' (member)');
				} else if(g.pending) {
					createTiddlyElement(li, 'span', null, 'remoteGroupPending', ' - request sent, waiting for an administrator ');
					createTiddlyButton(li, 'withdraw request', 'Withdraw your request to join this group', function() {
						if(!confirm("Withdraw your request to join '" + g.name + "'?")) return false;
						rs.cancelGroupRequest(g.pending.id, function(ok, message) {
							if(!ok) {
								displayMessage('Could not withdraw the request: ' + message);
								return;
							}
							displayMessage("Request to join '" + g.name + "' withdrawn");
							rs.loadCompanyGroups(function() { rs.refreshViews(); });
						});
						return false;
					});
				} else if(g.canRequest) {
					createTiddlyElement(li, 'span', null, null, ' ');
					createTiddlyButton(li, 'request to join', 'Ask an administrator to add you to this group', function() {
						var note = prompt("Ask to join '" + g.name + "'.\n\nMessage for the administrators (optional):", '');
						if(note === null) return false; // Cancel
						rs.requestGroup(g.name, note, function(ok, result) {
							if(!ok) {
								displayMessage('Request not sent: ' + result);
								return;
							}
							displayMessage("Request to join '" + g.name + "' sent. An administrator will decide.");
							rs.loadCompanyGroups(function() { rs.refreshViews(); });
						});
						return false;
					});
				}
			})(cgi.groups[gi]);
		}
	}
};

// A ready-made page with the three sections, linked from the main menu (both are shadow
// tiddlers: edit them like any tiddler; a MainMenu tiddler of your own replaces the link)
config.shadowTiddlers.MyRemoteAccount =
	"<<remoteLogin>>\n<<remoteMyAccess>>\n<<remoteCompanyGroups>>";
if(config.shadowTiddlers.MainMenu !== undefined && config.shadowTiddlers.MainMenu.indexOf('MyRemoteAccount') === -1) {
	config.shadowTiddlers.MainMenu += "\n[[My account|MyRemoteAccount]]";
}

//--
//-- Configuration macro (backstage -> remote storage)
//--
config.macros.remoteStorage = {
	label: "Remote Storage Settings",
	prompt: "Configure remote storage server",
	handler: function(place) {
		config.extensions.RemoteStorage.drawView(place, 'remoteStorage', { backstage: true });
	},
	draw: function(wrapper, opts) {
		var rs = config.extensions.RemoteStorage;

		createTiddlyElement(wrapper, 'h3', null, null, 'Remote Storage Configuration');

		var form = createTiddlyElement(wrapper, 'div');

		// Server URL
		createTiddlyElement(form, 'label', null, null, 'Server URL: ');
		var urlInput = createTiddlyElement(form, 'input', null, null);
		urlInput.type = 'text';
		urlInput.value = config.extensions.RemoteStorage.serverUrl;
		urlInput.style.width = '300px';
		createTiddlyElement(form, 'br');
		if(rs.builtInServerUrl()) {
			createTiddlyElement(form, 'div', null, 'remoteStorageHint',
				'This address is built into this wiki file (tiddler ' + rs.BUILT_IN_URL_TIDDLER + ').');
		}

		// API Key
		createTiddlyElement(form, 'label', null, null, 'API Key (optional): ');
		var keyInput = createTiddlyElement(form, 'input', null, null);
		keyInput.type = 'password';
		keyInput.value = config.extensions.RemoteStorage.apiKey;
		keyInput.style.width = '300px';
		createTiddlyElement(form, 'br');

		// Auto sync
		createTiddlyElement(form, 'label', null, null, 'Auto-sync: ');
		var autoSyncCheck = createTiddlyElement(form, 'input', null, null);
		autoSyncCheck.type = 'checkbox';
		autoSyncCheck.checked = config.extensions.RemoteStorage.autoSync;
		createTiddlyElement(form, 'br');

		// Lazy loading
		createTiddlyElement(form, 'label', null, null, 'Lazy loading (load when opened): ');
		var lazyCheck = createTiddlyElement(form, 'input', null, null);
		lazyCheck.type = 'checkbox';
		lazyCheck.checked = config.extensions.RemoteStorage.lazyLoading;
		createTiddlyElement(form, 'br');

		// Remote search
		createTiddlyElement(form, 'label', null, null, 'Search remote tiddlers: ');
		var searchCheck = createTiddlyElement(form, 'input', null, null);
		searchCheck.type = 'checkbox';
		searchCheck.checked = config.extensions.RemoteStorage.searchRemote;
		createTiddlyElement(form, 'br');

		// Cache timeout
		createTiddlyElement(form, 'label', null, null, 'Cache timeout (ms): ');
		var cacheInput = createTiddlyElement(form, 'input', null, null);
		cacheInput.type = 'number';
		cacheInput.value = config.extensions.RemoteStorage.cacheTimeout;
		createTiddlyElement(form, 'br');

		// Save button
		createTiddlyButton(form, 'Save Settings', 'Save remote storage configuration', function() {
			// A login belongs to one server: changing the server URL logs out
			var oldUrl = config.extensions.RemoteStorage.serverUrl;
			if(config.extensions.RemoteStorage.authToken && oldUrl && oldUrl !== urlInput.value) {
				config.extensions.RemoteStorage.clearSession();
				config.extensions.RemoteStorage.removeRemoteTiddlersLocally();
				displayMessage('Server URL changed: you were logged out of ' + oldUrl);
			}
			config.extensions.RemoteStorage.serverUrl = urlInput.value;
			// A wiki with a built-in address keeps the new one in the file too (step 14c):
			// otherwise the old address would come back with the next reload
			var builtInTiddler = store.fetchTiddler(rs.BUILT_IN_URL_TIDDLER);
			if(builtInTiddler && rs.builtInServerUrl() !== urlInput.value.replace(/\/+$/, '')) {
				store.saveTiddler(builtInTiddler.title, builtInTiddler.title, urlInput.value,
					config.options.txtUserName, new Date(), builtInTiddler.tags, merge({}, builtInTiddler.fields));
				displayMessage('The server address built into this wiki file was changed too - save the wiki');
			}
			// The upgrade address in backstage -> tweak follows the built-in address
			if(typeof rs.applyUpgradeUrl === 'function') rs.applyUpgradeUrl();
			config.extensions.RemoteStorage.apiKey = keyInput.value;
			config.extensions.RemoteStorage.autoSync = autoSyncCheck.checked;
			config.extensions.RemoteStorage.lazyLoading = lazyCheck.checked;
			config.extensions.RemoteStorage.searchRemote = searchCheck.checked;
			config.extensions.RemoteStorage.cacheTimeout = parseInt(cacheInput.value);

			// Save to localStorage
			if(window.localStorage) {
				localStorage.setItem('RemoteStorage.serverUrl', config.extensions.RemoteStorage.serverUrl);
				localStorage.setItem('RemoteStorage.apiKey', config.extensions.RemoteStorage.apiKey);
				localStorage.setItem('RemoteStorage.autoSync', config.extensions.RemoteStorage.autoSync);
				localStorage.setItem('RemoteStorage.lazyLoading', config.extensions.RemoteStorage.lazyLoading);
				localStorage.setItem('RemoteStorage.searchRemote', config.extensions.RemoteStorage.searchRemote);
				localStorage.setItem('RemoteStorage.cacheTimeout', config.extensions.RemoteStorage.cacheTimeout);
			}

			displayMessage('Remote storage settings saved');

			// Trigger list sync after settings change
			if(config.extensions.RemoteStorage.autoSync) {
				config.extensions.RemoteStorage.syncRemoteList();
			}
			rs.refreshViews();
			// The sections in tiddlers may now belong to another server: learn its login mode
			if(!rs.authToken) rs.checkServerMode();
		});

		// Test connection button
		createTiddlyButton(form, 'Test Connection', 'Test connection to remote server', function() {
			var adaptor = new RemoteStorageAdaptor();
			adaptor.host = urlInput.value;
			adaptor.apiKey = keyInput.value;

			adaptor.getTiddlerList({}, null, function(context) {
				if(context.status) {
					displayMessage('Connection successful! Found ' +
						(context.tiddlers ? context.tiddlers.length : 0) + ' remote tiddlers');
				} else {
					displayMessage('Connection failed: ' + context.statusText);
				}
			});
		});

		// Sync now button
		createTiddlyButton(form, 'Sync Remote List', 'Sync the remote tiddler list now', function() {
			config.extensions.RemoteStorage.syncRemoteList();
		});

		// Account, My access, Company groups: the same views as the three macros (step 08d)
		rs.drawView(wrapper, 'remoteLogin', { backstage: true });
		rs.drawView(wrapper, 'remoteMyAccess', { backstage: true });
		rs.drawView(wrapper, 'remoteCompanyGroups', { backstage: true });

		// Status display
		var statusDiv = createTiddlyElement(wrapper, 'div', null, 'remoteStorageStatus');
		createTiddlyElement(statusDiv, 'h4', null, null, 'Status');
		var statusText = 'Online: ' + config.extensions.RemoteStorage.isOnline;
		statusText += '\nLogged in: ' + (config.extensions.RemoteStorage.authToken ?
			config.extensions.RemoteStorage.username : 'no');
		statusText += '\nLazy Loading: ' + (config.extensions.RemoteStorage.lazyLoading ? 'Enabled' : 'Disabled');
		statusText += '\nRemote Search: ' + (config.extensions.RemoteStorage.searchRemote ? 'Enabled' : 'Disabled');
		statusText += '\nCached tiddlers: ' + Object.keys(config.extensions.RemoteStorage.cache).length;
		statusText += '\nPending changes: ' + Object.keys(config.extensions.RemoteStorage.pendingChanges).length;
		statusText += '\nLast sync: ' + (config.extensions.RemoteStorage.lastSyncTime ?
			new Date(config.extensions.RemoteStorage.lastSyncTime).toLocaleString() : 'Never');
		createTiddlyElement(statusDiv, 'pre', null, null, statusText);

		// Sync pending changes button
		if(Object.keys(config.extensions.RemoteStorage.pendingChanges).length > 0) {
			createTiddlyButton(statusDiv, 'Sync Pending Changes', 'Sync pending offline changes', function() {
				config.extensions.RemoteStorage.syncPendingChanges();
				displayMessage('Syncing pending changes...');
			});
		}
	}
};

// Load settings from localStorage on startup
if(window.localStorage) {
	var url = localStorage.getItem('RemoteStorage.serverUrl');
	if(url) config.extensions.RemoteStorage.serverUrl = url;

	var key = localStorage.getItem('RemoteStorage.apiKey');
	if(key) config.extensions.RemoteStorage.apiKey = key;

	var autoSync = localStorage.getItem('RemoteStorage.autoSync');
	if(autoSync) config.extensions.RemoteStorage.autoSync = autoSync === 'true';

	var lazyLoading = localStorage.getItem('RemoteStorage.lazyLoading');
	if(lazyLoading) config.extensions.RemoteStorage.lazyLoading = lazyLoading === 'true';

	var searchRemote = localStorage.getItem('RemoteStorage.searchRemote');
	if(searchRemote) config.extensions.RemoteStorage.searchRemote = searchRemote === 'true';

	var timeout = localStorage.getItem('RemoteStorage.cacheTimeout');
	if(timeout) config.extensions.RemoteStorage.cacheTimeout = parseInt(timeout);

	// Saved login (servers with user accounts); checked with the server on startup
	var savedToken = localStorage.getItem('RemoteStorage.authToken');
	if(savedToken) config.extensions.RemoteStorage.authToken = savedToken;
	var savedUser = localStorage.getItem('RemoteStorage.username');
	if(savedUser) config.extensions.RemoteStorage.username = savedUser;
	var lastUser = localStorage.getItem('RemoteStorage.lastUser');
	if(lastUser) config.extensions.RemoteStorage.lastUser = lastUser;
}

// Ready-made wiki for users (step 14c): the server address can be built into the wiki file
// as the tiddler "RemoteStorageServerUrl" (its text = the address, e.g.
// http://internal.example.ts.net:8080). It wins over the address remembered by the browser,
// because every local wiki file shares that one browser storage - so this file always
// talks to its own server, and users never have to type the address.
config.extensions.RemoteStorage.BUILT_IN_URL_TIDDLER = 'RemoteStorageServerUrl';
config.extensions.RemoteStorage.builtInServerUrl = function() {
	var t = store.fetchTiddler(this.BUILT_IN_URL_TIDDLER);
	if(!t || !t.text) return '';
	var url = String(t.text).split('\n')[0].replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
	return /^https?:\/\/[^\s\/?#]+(\/[^\s?#]*)?$/.test(url) ? url : '';
};
(function() {
	var rs = config.extensions.RemoteStorage;
	var builtIn = rs.builtInServerUrl();
	if(!builtIn || builtIn === rs.serverUrl) return;
	// A login remembered by the browser belongs to the address remembered there
	if(rs.authToken) rs.clearSession();
	rs.serverUrl = builtIn;
	if(window.localStorage) localStorage.setItem('RemoteStorage.serverUrl', builtIn);
})();

//--
//-- Edits are signed with the login name
//--
// TiddlyWiki signs every edit (modifier, creator) with the option txtUserName ("Username for
// signing your edits"). In a wiki that uses a server with user logins this name is the
// login name and cannot be changed by hand:
//   - logged in: the login name; after a logout: the last user of this browser;
//     never logged in yet: "(not logged in)"
//   - the option is shown read-only (sidebar options, backstage -> tweak)
//   - every save is signed with it, even if the option was changed some other way
// The server signs remote tiddlers itself as well, so a name changed in the browser never
// reaches shared tiddlers. Wikis without such a server keep the normal, editable option.
config.extensions.RemoteStorage.NOT_LOGGED_IN_NAME = '(not logged in)';
config.extensions.RemoteStorage.userNameLocked = function() {
	return !!(this.username || this.lastUser || this.builtInServerUrl() ||
		(this.serverInfo && this.serverInfo.authMode === 'users'));
};
config.extensions.RemoteStorage.signingName = function() {
	return this.username || this.lastUser || this.NOT_LOGGED_IN_NAME;
};
// Put the signing name into the option and into option fields already on the page
config.extensions.RemoteStorage.applyUserName = function() {
	if(!this.userNameLocked()) return;
	var name = this.signingName();
	config.options.txtUserName = name;
	var fields = $('input[option=txtUserName]');
	if(fields && typeof fields.each === 'function') {
		fields.each(function(i, el) { el.value = name; });
	}
};
// store.saveTiddler arguments: (title, newTitle, newBody, modifier, modified, tags, fields,
// clearChangeCount, created, creator). Replace modifier/creator when they are the current
// value of the option (= "signed by the current user"). A Tiddler object as the first
// argument is saved as it is (imports, programmatic saves).
config.extensions.RemoteStorage.signSaveArguments = function(args) {
	if(!this.userNameLocked() || args[0] instanceof Tiddler) return;
	var current = config.options.txtUserName;
	var name = this.signingName();
	if(args[3] !== undefined && args[3] === current) args[3] = name;
	if(args[9] !== undefined && args[9] === current) args[9] = name;
	config.options.txtUserName = name;
};
// The option field for txtUserName is read-only while the name is locked
(function() {
	var types = config.macros.option && config.macros.option.types;
	if(!types || !types.txt || typeof types.txt.create !== 'function' || types.txt.create.remoteStorageLocked) return;
	var originalCreate = types.txt.create;
	types.txt.create = function(place, type, opt, className, desc) {
		var rs = config.extensions.RemoteStorage;
		if(opt !== 'txtUserName' || !rs.userNameLocked()) return originalCreate.apply(this, arguments);
		rs.applyUserName();
		var field = originalCreate.apply(this, arguments);
		if(field) {
			field.readOnly = true;
			field.value = rs.signingName();
			field.title = 'Your edits are signed with your wiki login name. It changes when you log in as another user.';
			field.onchange = function() { this.value = config.extensions.RemoteStorage.signingName(); return false; };
		}
		return field;
	};
	types.txt.create.remoteStorageLocked = true;
})();
config.extensions.RemoteStorage.applyUserName();

//--
//-- Update this wiki from the server (backstage -> upgrade)
//--
// A wiki with a built-in server address upgrades from that server's ready-made wiki
// (<address>/wiki/download), so it also gets the newest plugin. The address is shown in
// backstage -> tweak ("Custom URI to download TiddlyWiki core from (when upgrading)").
// The plugin fills it in at every start and keeps it equal to the built-in address; it is
// never stored. An own address typed there is stored by TiddlyWiki as usual and wins.
config.extensions.RemoteStorage.upgradeSourceUrl = function() {
	var builtIn = this.builtInServerUrl();
	return builtIn ? builtIn + '/wiki/download' : '';
};
config.extensions.RemoteStorage.autoUpgradeUrl = '';   // the value the plugin put into the option
config.extensions.RemoteStorage.applyUpgradeUrl = function() {
	var url = this.upgradeSourceUrl();
	var current = config.options.txtUpgradeCoreURI;
	if(current && current !== this.autoUpgradeUrl) return;   // the user's own address
	config.options.txtUpgradeCoreURI = url;
	this.autoUpgradeUrl = url;
	var fields = $('input[option=txtUpgradeCoreURI]');
	if(fields && typeof fields.each === 'function') {
		fields.each(function(i, el) { el.value = url; });
	}
};
// After an upgrade these come from the server's file; for every other tiddler the
// version in this wiki wins (the server's file also has starter tiddlers such as
// SiteTitle or Welcome, which a user may have changed)
config.extensions.RemoteStorage.serverWinsOnUpgrade = function(tiddler) {
	if(!tiddler) return false;
	if(tiddler.title === this.BUILT_IN_URL_TIDDLER) return true;
	return !!(tiddler.tags && tiddler.tags.indexOf('systemConfig') !== -1);
};
(function() {
	var rs = config.extensions.RemoteStorage;
	var up = config.macros.upgrade;
	if(up && typeof up.getSourceURL === 'function' && !up.getSourceURL.remoteStorage) {
		var coreGetSourceURL = up.getSourceURL;
		up.getSourceURL = function() {
			rs.applyUpgradeUrl();
			return config.options.txtUpgradeCoreURI || coreGetSourceURL.call(this);
		};
		up.getSourceURL.remoteStorage = true;
		if(rs.upgradeSourceUrl()) {
			up.wizardTitle = 'Update this wiki from the wiki server';
			up.step1Title = 'Update this wiki from the wiki server';
			up.step1Html = "This downloads the newest version of this wiki from " +
				"<a href='%0' class='externalLink' target='_blank'>%1</a>: the TiddlyWiki core and the " +
				"newest plugins. Your own tiddlers are kept.<br><br>" +
				"One backup copy of this file goes to your downloads folder. If the browser asks for a file, " +
				"choose <b>this same wiki file</b> and allow saving.";
			up.step2Html_restore = "The wiki server has the same TiddlyWiki version (%0). " +
				"Click 'start' to install the newest plugins and settings from the server.";
		}
	}
	// Only used when TiddlyWiki's own upgrade ran (no built-in address, or plugin 1.17.0):
	// it calls upgradeFrom(backupPath) after loading the new file. Same as the core
	// version, except that a tiddler in both files is taken from this wiki unless
	// serverWinsOnUpgrade() says otherwise.
	if(typeof window.upgradeFrom === 'function' && !window.upgradeFrom.remoteStorage) {
		window.upgradeFrom = function(path) {
			tw.io.loadFile(path, function(oldTw) {
				var importStore = new TiddlyWiki();
				importStore.importTiddlyWiki(oldTw);
				importStore.forEachTiddler(function(title, tiddler) {
					var fromServer = store.fetchTiddler(title);
					if(!fromServer) {
						store.addTiddler(tiddler);
					} else if(!rs.serverWinsOnUpgrade(fromServer)) {
						// TiddlyWiki's own delete: never a delete on the server
						originalDeleteTiddler.call(store, title);
						store.addTiddler(tiddler);
					}
				});
				refreshDisplay();
				saveChanges();
				alert(config.messages.upgradeDone.format([formatVersion()]));
				window.location = stripUpgradePartsFromURI(window.location.toString());
			});
		};
		window.upgradeFrom.remoteStorage = true;
	}
	// Show the server's address in backstage -> tweak from the start
	rs.applyUpgradeUrl();
	// TiddlyWiki stores every option that differs from its default in its options cookie
	// whenever any option is saved. Values set by this plugin (the upgrade address, the
	// login name) are not stored: they are set again at every start, follow a changed
	// server address or login, and do not reach other wiki files that share the cookie.
	if(typeof tw !== 'undefined' && tw.options && typeof tw.options.hasDefaultValue === 'function' &&
			!tw.options.hasDefaultValue.remoteStorage) {
		var coreHasDefaultValue = tw.options.hasDefaultValue;
		tw.options.hasDefaultValue = function(name) {
			if(name === 'txtUpgradeCoreURI' && rs.autoUpgradeUrl &&
					config.options.txtUpgradeCoreURI === rs.autoUpgradeUrl) return true;
			if(name === 'txtUserName' && rs.userNameLocked()) return true;
			return coreHasDefaultValue.apply(this, arguments);
		};
		tw.options.hasDefaultValue.remoteStorage = true;
	}
})();

// ---- The upgrade itself, for a wiki with a built-in address ----
// TiddlyWiki's own upgrade writes files with window.saveFile. Chrome and Edge do not allow
// that: the new file became a download ("Muhoort-Wiki (1).html") without the user's
// tiddlers. Here the new file is put together in the open page and written into the user's
// own wiki file through the browser's file access (the same file handle "save changes" of
// ContinuousSavingPlugin uses). The user picks the file at most once.
// Order: choose and check the file -> one backup download -> merge -> write -> reload.
// The browser replaces the file only when everything is written, so a failed or cancelled
// upgrade leaves it as it was.
config.extensions.RemoteStorage.upgradeText = {
	openEditors: 'Some tiddlers are still open for editing. Finish (done) or cancel them first, then upgrade.',
	nothingChanged: 'Nothing changed: your wiki file is as it was.',
	cancelled: 'No file was chosen, or the browser was not allowed to save it.',
	badDownload: 'The downloaded file is not a TiddlyWiki file.',
	notAWiki: 'The chosen file is not a TiddlyWiki file: ',
	wrongFile: 'You chose "%0", but this wiki is "%1". Please choose "%1".',
	noBackup: 'The backup copy could not be saved.',
	done: 'The update is complete. Your own tiddlers are kept. The wiki reloads now.',
	downloaded: 'This browser cannot change files directly, so the updated wiki was DOWNLOADED. ' +
		'It contains your own tiddlers: put it in place of your old wiki file ("%0"). Chrome and Edge can do this by themselves.',
	reloadQuestion: '\n\nThe wiki reloads now. If the browser asks about unsaved changes: "Cancel" keeps this page open with them.',
	choosing: 'If the browser asks, choose this wiki file and allow saving ...',
	saving: 'Saving the updated wiki ...'
};
config.extensions.RemoteStorage.ownFileHandles = {};
// The file handles of "save changes" (by local path), or null without file access (Firefox)
config.extensions.RemoteStorage.wikiFileHandles = function() {
	if(!window.showOpenFilePicker) return null;
	var io = config.extensions.fileIO;
	return io && io.fileHandles ? io.fileHandles : this.ownFileHandles;
};
// Promise of { original, write(html) }; rejected (with a readable message) if the user
// cancels, chooses another file, or does not allow saving
config.extensions.RemoteStorage.openWikiFile = function(localPath) {
	var text = this.upgradeText;
	var handles = this.wikiFileHandles();
	if(!handles) {
		return Promise.resolve({
			original: loadOriginal(localPath),
			write: function(html) { return saveFile(localPath, html); }
		});
	}
	var known = handles[localPath] && (handles[localPath].load || handles[localPath].save);
	var ownName = localPath.split(/[\/\\]/).pop();
	var handle;
	return Promise.resolve(known || window.showOpenFilePicker().then(function(list) { return list[0]; })).then(function(h) {
		handle = h;
		if(handle.name.toLowerCase() !== ownName.toLowerCase()) {
			delete handles[localPath];   // ask again next time
			throw new Error(text.wrongFile.replace('%0', handle.name).split('%1').join(ownName));
		}
		return handle.requestPermission ? handle.requestPermission({ mode: 'readwrite' }) : 'granted';
	}).then(function(permission) {
		if(permission !== 'granted') throw new Error(text.cancelled);
		return handle.getFile();
	}).then(function(file) {
		return file.text();
	}).then(function(original) {
		if(!locateStoreArea(original)) {
			delete handles[localPath];
			throw new Error(text.notAWiki + handle.name);
		}
		handles[localPath] = { load: handle };
		return {
			original: original,
			write: function(html) {
				return handle.createWritable().then(function(writable) {
					return writable.write(html).then(function() { return writable.close(); });
				}).then(function() { return true; });
			}
		};
	});
};
// Puts the server file's tiddlers into this wiki (rules: serverWinsOnUpgrade). Nothing is
// sent to the server. Returns a function that undoes it.
config.extensions.RemoteStorage.mergeServerWiki = function(html) {
	var rs = this;
	var wasDirty = store.isDirty();
	var changes = [];
	var serverStore = new TiddlyWiki();
	serverStore.importTiddlyWiki(html);
	serverStore.forEachTiddler(function(title, tiddler) {
		var own = store.fetchTiddler(title);
		if(own && !rs.serverWinsOnUpgrade(tiddler)) return;
		changes.push({ title: title, own: own });
		// TiddlyWiki's own delete: never a delete on the server
		if(own) originalDeleteTiddler.call(store, title);
		store.addTiddler(tiddler);
	});
	return function undo() {
		changes.forEach(function(change) {
			originalDeleteTiddler.call(store, change.title);
			if(change.own) store.addTiddler(change.own);
		});
		store.setDirty(wasDirty);
	};
};
// Returns a promise of true (the wiki file is updated) or false
config.extensions.RemoteStorage.upgradeInPlace = function(wizard, newHtml) {
	var rs = this;
	var text = rs.upgradeText;
	var localPath = tw.io.getOriginalLocalPath();
	var undo = null;
	// Ends without an updated file: the page is put back as it was, then reloaded. With
	// unsaved changes the browser asks before it reloads (TiddlyWiki's own check).
	function stop(message) {
		if(undo) undo();
		config.saveByDownload = false;
		config.saveByManualDownload = false;
		wizard.setButtons([], message);
		alert(message + (store.isDirty() ? text.reloadQuestion : ''));
		window.location.reload();
		return false;
	}
	wizard.setButtons([], text.choosing);
	return Promise.resolve().then(function() {
		if(!locateStoreArea(newHtml)) throw new Error(text.badDownload);
		return rs.openWikiFile(localPath);
	}).then(function(file) {
		wizard.setButtons([], text.saving);
		if(!saveFile(getBackupPath(localPath, config.macros.upgrade.backupExtension), file.original)) {
			throw new Error(text.noBackup);
		}
		config.saveByDownload = false;
		config.saveByManualDownload = false;
		undo = rs.mergeServerWiki(newHtml);
		return file.write(updateOriginal(newHtml, null, localPath));
	}).then(function(saved) {
		if(!saved) throw new Error(text.cancelled);
		if(config.saveByDownload || config.saveByManualDownload) {
			return stop(text.downloaded.replace('%0', localPath));
		}
		store.setDirty(false);
		alert(text.done);
		window.location.reload();
		return true;
	}).catch(function(ex) {
		// AbortError: the file dialog was closed; NotAllowedError: saving was not allowed
		var reason = !ex || ex.name === 'AbortError' || ex.name === 'NotAllowedError' ? text.cancelled : ex.message;
		return stop(text.nothingChanged + '\n\n' + reason);
	});
};
(function() {
	var rs = config.extensions.RemoteStorage;
	var up = config.macros.upgrade;
	if(!up || typeof up.onClickUpgrade !== 'function' || up.onClickUpgrade.remoteStorage) return;
	var coreOnClickUpgrade = up.onClickUpgrade;
	var coreOnStartUpgrade = up.onStartUpgrade;
	function editorsOpen() {
		if(!story.areAnyDirty()) return false;
		alert(rs.upgradeText.openEditors);
		return true;
	}
	// "upgrade": only fetch the new file. Unsaved changes are no problem, they are saved
	// together with the update.
	up.onClickUpgrade = function(e) {
		if(!rs.upgradeSourceUrl()) return coreOnClickUpgrade.apply(this, arguments);
		if(!window.allowSave()) {
			alert(up.errorCantUpgrade);
			return false;
		}
		if(editorsOpen()) return false;
		var w = new Wizard(this);
		var sourceURL = up.getSourceURL();
		w.setButtons([], up.statusLoadingCore);
		up.loadLatestCore(function(data, textStatus, xhr) {
			up.onLoadCore(true, w, xhr.responseText, sourceURL, xhr);
		}, function(xhr) {
			up.onLoadCore(false, w, null, sourceURL, xhr);
		});
		return false;
	};
	up.onClickUpgrade.remoteStorage = true;
	// "start"
	up.onStartUpgrade = function(wizard, newHtml) {
		if(!rs.upgradeSourceUrl()) return coreOnStartUpgrade.apply(this, arguments);
		if(editorsOpen()) return false;
		return rs.upgradeInPlace(wizard, newHtml);
	};
})();

// Add to backstage
config.backstageTasks.push('remoteStorage');
merge(config.tasks, {
	remoteStorage: {
		text: 'remote storage',
		tooltip: 'Configure remote storage for tiddlers',
		content: '<<remoteStorage>>'
	}
});

// Auto-sync remote list on startup
jQuery(document).ready(function() {
	if(config.extensions.RemoteStorage.autoSync && config.extensions.RemoteStorage.serverUrl) {
		setTimeout(function() {
			// Check a saved login first (does nothing without one), then sync as before
			config.extensions.RemoteStorage.refreshMe(function() {
				// Show the checked login (name, groups) in the Account / My access views
				config.extensions.RemoteStorage.refreshViews();

				// Always sync the remote list first
				config.extensions.RemoteStorage.syncRemoteList();

				// Sync pending changes
				config.extensions.RemoteStorage.syncPendingChanges();

				// If not using lazy loading, also sync tiddler content
				if(!config.extensions.RemoteStorage.lazyLoading) {
					setTimeout(function() {
						config.extensions.RemoteStorage.syncRemoteTiddlers();
					}, 2000);
				}
			});
		}, 1000);
	}
});

})(jQuery);
//}}}