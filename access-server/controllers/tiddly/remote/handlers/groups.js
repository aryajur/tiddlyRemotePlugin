/**
 * Company groups and join requests for the logged-in user (step 08b, AUTH_MODE=users)
 *
 *   GET    /api/me/groups               -> DATA: {
 *                                            username, isAdmin, myGroups,
 *                                            groups: [ {name, description, visibility, member,
 *                                                       pending: {id, message, created} | null,
 *                                                       canRequest} ],
 *                                            pendingCount }
 *          A normal user gets every PUBLIC group plus the private groups they are in
 *          (administrators-only groups never). An administrator gets every group.
 *   POST   /api/me/group-requests {group, message?}  -> ask to join a public group
 *                                                       DATA: { request }
 *   DELETE /api/me/group-requests/<id>               -> withdraw my pending request
 *                                                       DATA: { request }
 *
 * Only administrators approve or reject (handlers/admin.js, the admin panel).
 * A group that is not public answers exactly like a missing one (404), so private
 * and administrators-only group names cannot be discovered.
 */
const log = require('../../../../lib/log_helper');
const request = require('../../../../lib/request');
const response = require('../../../../lib/response');
const users = require('../../../../lib/users');
const requests = require('../../../../lib/requests');

const REQUESTS_PREFIX = '/api/me/group-requests/';
const NO_SUCH_GROUP = 'No such group';

function list(ctx) {
	const user = ctx.user;
	const defs = users.loadGroups().groups;
	const data = requests.load();
	const result = Object.keys(defs).sort()
		.map(name => {
			const visibility = users.groupVisibility(defs[name]);
			const member = user.groups.indexOf(name) !== -1;
			if (!user.isAdmin && visibility !== 'public' && !member) return null;
			const pending = requests.pendingFor(data, user.username, name);
			return {
				name: name,
				description: defs[name].description || '',
				visibility: visibility,
				member: member,
				pending: pending ? { id: pending.id, message: pending.message || '', created: pending.created } : null,
				canRequest: !user.isAdmin && visibility === 'public' && !member && !pending
			};
		})
		.filter(g => g !== null);
	response.ok(ctx, {
		username: user.username,
		isAdmin: user.isAdmin,
		myGroups: user.groups,
		groups: result,
		pendingCount: requests.pendingCount(data, user.username)
	});
}

function create(ctx) {
	const user = ctx.user;
	const body = request.jsonBody(ctx);
	if (body.error) return response.error(ctx, 400, body.error);
	const b = body.data;
	if (!b || typeof b !== 'object' || Array.isArray(b)) return response.error(ctx, 400, 'Request body must be a JSON object');
	if (user.isAdmin) return response.error(ctx, 400, 'Administrators can already access every group');

	const group = typeof b.group === 'string' ? b.group.trim().toLowerCase() : '';
	if (!group) return response.error(ctx, 400, 'group is required');
	const def = users.loadGroups().groups[group];
	const member = user.groups.indexOf(group) !== -1;
	if (member) return response.error(ctx, 409, 'You are already a member of "' + group + '"');
	if (!def || users.groupVisibility(def) !== 'public') return response.error(ctx, 404, NO_SUCH_GROUP);

	const message = requests.cleanText(b.message, 'message');
	if (message.error) return response.error(ctx, 400, message.error);

	const data = requests.load();
	if (requests.pendingFor(data, user.username, group)) {
		return response.error(ctx, 409, 'You already asked to join "' + group + '". An administrator will decide.');
	}
	if (requests.pendingCount(data, user.username) >= requests.MAX_PENDING_PER_USER) {
		return response.error(ctx, 429, 'Too many open requests. Wait for an administrator to handle them.');
	}
	const r = {
		id: requests.newId(),
		username: user.username,
		group: group,
		message: message.text,
		status: 'pending',
		created: new Date().toISOString()
	};
	data.requests.push(r);
	requests.save(data);
	log.notice(ctx, 'GROUP REQUEST ', user.username, ': asks to join "', group, '"');
	response.ok(ctx, { request: requests.publicRequest(r) });
}

function cancel(ctx) {
	const id = request.titleFromUri(ctx, REQUESTS_PREFIX) || '';
	const data = requests.load();
	const r = requests.find(data, id);
	// Someone else's request answers like a missing one
	if (!r || r.username !== ctx.user.username) return response.error(ctx, 404, 'No such request');
	if (r.status !== 'pending') return response.error(ctx, 409, 'This request was already ' + r.status);
	r.status = 'cancelled';
	r.decided = new Date().toISOString();
	r.decidedBy = ctx.user.username;
	requests.save(data);
	log.notice(ctx, 'GROUP REQUEST ', ctx.user.username, ': withdrew the request to join "', r.group, '"');
	response.ok(ctx, { request: requests.publicRequest(r) });
}

module.exports = { list, create, cancel };
