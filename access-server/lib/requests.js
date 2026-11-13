/**
 * requests - requests to join a group (step 08b), in <DATA_DIR>/requests.json
 *
 *   { "version": 1, "requests": [ {
 *         id, username, group, message,
 *         status: "pending" | "approved" | "rejected" | "cancelled",
 *         created,                          when the user asked
 *         decided, decidedBy, reason        filled when approved / rejected / cancelled
 *   } ] }
 *
 * A user asks to join a PUBLIC group (handlers/groups.js); an administrator
 * approves (the group is added to the user) or rejects (handlers/admin.js).
 * Handled requests are kept as history for the admin panel. Requests of a deleted
 * user or group are removed with it.
 *
 * Like users.json, the file is re-read on every call (no caching).
 * Lua port: same functions with cjson + fileio.
 */
const path = require('path');
const nodeCrypto = require('crypto');
const storage = require('./storage');
const fileio = require('./fileio');

const MAX_MESSAGE = 500;      // characters in a request message or a rejection reason
const MAX_PENDING_PER_USER = 20;

function requestsFile() { return path.join(storage.dataDir(), 'requests.json'); }

function load() {
	const text = fileio.read(requestsFile());
	const data = text === null ? { version: 1, requests: [] } : JSON.parse(text);
	if (!Array.isArray(data.requests)) data.requests = [];
	return data;
}

function save(data) {
	fileio.writeSafe(requestsFile(), JSON.stringify(data, null, 2));
}

function newId() {
	return nodeCrypto.randomBytes(8).toString('hex');
}

function find(data, id) {
	return data.requests.find(r => r.id === id) || null;
}

// The pending request of this user for this group, or null
function pendingFor(data, username, group) {
	return data.requests.find(r => r.status === 'pending' && r.username === username && r.group === group) || null;
}

function pendingCount(data, username) {
	return data.requests.filter(r => r.status === 'pending' && r.username === username).length;
}

// Clean an optional text from a request (message or reason). Returns { text } or { error }
function cleanText(value, what) {
	if (value === undefined || value === null) return { text: '' };
	if (typeof value !== 'string') return { error: what + ' must be text' };
	const text = value.trim();
	if (text.length > MAX_MESSAGE) return { error: what + ' is too long (at most ' + MAX_MESSAGE + ' characters)' };
	return { text: text };
}

// What a request looks like in replies (the same fields, always all present)
function publicRequest(r) {
	return {
		id: r.id,
		username: r.username,
		group: r.group,
		message: r.message || '',
		status: r.status,
		created: r.created || null,
		decided: r.decided || null,
		decidedBy: r.decidedBy || null,
		reason: r.reason || ''
	};
}

// Remove every request of a user, or for a group (when that user / group is deleted).
// Returns the number removed.
function removeWhere(test) {
	const data = load();
	const before = data.requests.length;
	data.requests = data.requests.filter(r => !test(r));
	const removed = before - data.requests.length;
	if (removed) save(data);
	return removed;
}

module.exports = {
	MAX_MESSAGE, MAX_PENDING_PER_USER,
	requestsFile, load, save, newId, find, pendingFor, pendingCount, cleanText, publicRequest, removeWhere
};
