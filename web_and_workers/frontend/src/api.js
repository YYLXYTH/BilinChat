import { dispatchAuthInvalid, getStoredToken } from './auth-storage.js';

const API_PREFIX = '/api';

function buildHeaders(extra = {}) {
	const headers = { ...extra };
	const token = getStoredToken();
	if (token) {
		headers.Authorization = `Bearer ${token}`;
	}
	return headers;
}

function buildBody(body) {
	if (body instanceof FormData || typeof body === 'string') {
		return body;
	}
	return body ? JSON.stringify(body) : undefined;
}

async function parseResponse(response, options = {}) {
	const contentType = response.headers.get('content-type') || '';
	let payload = '';
	if (response.status !== 204 && response.status !== 304) {
		payload = contentType.includes('application/json')
			? await response.json().catch(() => null)
			: await response.text().catch(() => '');
	}

	if (!response.ok) {
		const message =
			(payload && typeof payload === 'object' && payload.error) ||
			(typeof payload === 'string' && payload) ||
			'请求失败';
		const error = new Error(String(message));
		error.status = response.status;
		error.code = payload && typeof payload === 'object' ? payload.code || '' : '';
		error.payload = payload;

		if (response.status === 401 && !options.skipAuthInvalid && typeof window !== 'undefined') {
			dispatchAuthInvalid(String(message));
		}

		throw error;
	}

	return payload;
}

async function request(path, options = {}) {
	const { skipAuthInvalid = false, ...fetchOptions } = options;
	const response = await fetch(`${API_PREFIX}${path}`, {
		...fetchOptions,
		headers: buildHeaders(fetchOptions.headers),
		body: buildBody(fetchOptions.body)
	});
	return parseResponse(response, { skipAuthInvalid });
}

async function bootstrap(etag = '') {
	const response = await fetch(`${API_PREFIX}/bootstrap`, {
		headers: buildHeaders(etag ? { 'If-None-Match': etag } : {})
	});
	if (response.status === 304) {
		return { notModified: true, etag };
	}
	const payload = await parseResponse(response);
	return {
		...(payload || {}),
		etag: response.headers.get('etag') || ''
	};
}

function jsonOptions(method, body, extra = {}) {
	return {
		method,
		headers: { 'Content-Type': 'application/json', ...(extra.headers || {}) },
		body,
		...extra
	};
}

export default {
	login(credentials) {
		return request('/auth/login', {
			...jsonOptions('POST', credentials),
			skipAuthInvalid: true
		});
	},
	register(payload) {
		return request('/auth/register', {
			...jsonOptions('POST', payload),
			skipAuthInvalid: true
		});
	},
	logout() {
		return request('/auth/logout', { method: 'POST' });
	},
	session() {
		return request('/auth/session');
	},
	getSite() {
		return request('/site');
	},
	changePassword(payload) {
		return request('/auth/change-password', jsonOptions('POST', payload));
	},
	updateProfile(payload) {
		return request('/me/profile', jsonOptions('PATCH', payload));
	},
	updatePreferences(payload) {
		return request('/me/preferences', jsonOptions('PATCH', payload));
	},
	getUsers() {
		return request('/users');
	},
	bootstrap,
	getChannels() {
		return request('/channels');
	},
	createGroup(payload) {
		return request('/channels', jsonOptions('POST', payload));
	},
	joinChannel(channelId) {
		return request(`/channels/${channelId}/join`, { method: 'POST' });
	},
	getChannelMembers(channelId) {
		return request(`/channels/${channelId}/members`);
	},
	inviteChannelMembers(channelId, userIds) {
		return request(
			`/channels/${channelId}/invite`,
			jsonOptions('POST', { userIds })
		);
	},
	removeChannelMember(channelId, userId) {
		return request(`/channels/${channelId}/members/${userId}`, {
			method: 'DELETE'
		});
	},
	deleteOwnedChannel(channelId) {
		return request(`/channels/${channelId}`, { method: 'DELETE' });
	},
	updateChannel(channelId, payload) {
		return request(`/channels/${channelId}`, jsonOptions('PATCH', payload));
	},
	getChannelAnnouncements(channelId) {
		return request(`/channels/${channelId}/announcements`);
	},
	createChannelAnnouncement(channelId, content) {
		return request(
			`/channels/${channelId}/announcements`,
			jsonOptions('POST', { content })
		);
	},
	deleteChannelAnnouncement(channelId, announcementId) {
		return request(`/channels/${channelId}/announcements/${announcementId}`, {
			method: 'DELETE'
		});
	},
	updateChannelPreferences(channelId, payload) {
		return request(
			`/channels/${channelId}/preferences`,
			jsonOptions('PATCH', payload)
		);
	},
	clearChannelHistory(channelId) {
		return request(`/channels/${channelId}/clear-history`, { method: 'POST' });
	},
	updateMyMembership(channelId, payload) {
		return request(
			`/channels/${channelId}/my-membership`,
			jsonOptions('PATCH', payload)
		);
	},
	setMemberTitle(channelId, userId, title) {
		return request(
			`/channels/${channelId}/members/${userId}/title`,
			jsonOptions('PATCH', { title })
		);
	},
	leaveChannel(channelId) {
		return request(`/channels/${channelId}/leave`, { method: 'POST' });
	},
	transferChannelOwner(channelId, userId) {
		return request(
			`/channels/${channelId}/transfer-owner`,
			jsonOptions('POST', { userId })
		);
	},
	getRoomFiles(channelId, params = {}) {
		const query = new URLSearchParams();
		for (const [key, value] of Object.entries(params || {})) {
			if (value !== undefined && value !== null && value !== '') {
				query.set(key, String(value));
			}
		}
		const suffix = query.toString() ? `?${query.toString()}` : '';
		return request(`/channels/${channelId}/files${suffix}`);
	},
	getRoomEssences(channelId, params = {}) {
		const query = new URLSearchParams();
		for (const [key, value] of Object.entries(params || {})) {
			if (value !== undefined && value !== null && value !== '') {
				query.set(key, String(value));
			}
		}
		const suffix = query.toString() ? `?${query.toString()}` : '';
		return request(`/channels/${channelId}/essences${suffix}`);
	},
	addRoomEssence(channelId, messageId) {
		return request(
			`/channels/${channelId}/essences`,
			jsonOptions('POST', { messageId })
		);
	},
	removeRoomEssence(channelId, messageId) {
		return request(`/channels/${channelId}/essences/${messageId}`, {
			method: 'DELETE'
		});
	},
	searchUserMessages(params = {}) {
		const query = new URLSearchParams();
		for (const [key, value] of Object.entries(params || {})) {
			if (value !== undefined && value !== null && value !== '') {
				query.set(key, String(value));
			}
		}
		return request(`/messages/search?${query.toString()}`);
	},
	getMessageContext(roomId, messageId, limit = 15) {
		const query = new URLSearchParams({
			roomId: String(roomId),
			messageId: String(messageId),
			limit: String(limit)
		});
		return request(`/messages/context?${query.toString()}`);
	},
	getMessages(kind, roomId, before = null, limit = 50) {
		const query = new URLSearchParams({
			kind: String(kind),
			roomId: String(roomId),
			limit: String(limit)
		});
		if (before) {
			query.set('before', String(before));
		}
		return request(`/messages?${query.toString()}`);
	},
	sendMessage(payload) {
		return request('/messages', jsonOptions('POST', payload));
	},
	recallMessage(messageId) {
		return request(`/messages/${Number(messageId)}`, { method: 'DELETE' });
	},
	editMessage(messageId, content) {
		return request(
			`/messages/${Number(messageId)}`,
			jsonOptions('PATCH', { content })
		);
	},
	activeCalls(channelId, channelKind) {
		if (channelId && channelKind) {
			return request(
				`/calls/active?channelId=${Number(channelId)}&channelKind=${encodeURIComponent(channelKind)}`
			);
		}
		return request('/calls/active');
	},
	createCall(payload) {
		return request('/calls', jsonOptions('POST', payload));
	},
	callToken(callId) {
		return request(`/calls/${Number(callId)}/token`, { method: 'POST' });
	},
	endCall(callId) {
		return request(`/calls/${Number(callId)}/end`, { method: 'POST' });
	},
	getReads() {
		return request('/reads');
	},
	markRead(channelId, lastReadMessageId) {
		return request(
			'/reads',
			jsonOptions('POST', { channelId, lastReadMessageId })
		);
	},
	markReads(reads) {
		return request('/reads', jsonOptions('POST', { reads }));
	},
	syncMessages(options = {}) {
		const opts =
			typeof options === 'number' ? { since: options } : { ...(options || {}) };
		const query = new URLSearchParams();
		if (opts.since !== undefined && opts.since !== null && opts.since !== '') {
			query.set('since', String(opts.since));
		}
		if (opts.sinceTime) {
			query.set('sinceTime', String(opts.sinceTime));
		}
		if (opts.limit) {
			query.set('limit', String(opts.limit));
		}
		const suffix = query.toString() ? `?${query.toString()}` : '';
		return request(`/sync${suffix}`);
	},
	getInboxWebSocketUrl(deviceId = '') {
		const token = getStoredToken();
		const url = new URL('/api/ws/inbox', window.location.origin);
		url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
		url.searchParams.set('token', token || '');
		if (deviceId) {
			url.searchParams.set('deviceId', deviceId);
		}
		return url.toString();
	},
	openDm(userId) {
		return request('/dm/open', jsonOptions('POST', { userId }));
	},
	listDms() {
		return request('/dm');
	},
	uploadFile(file, options = {}) {
		const purpose = typeof options === 'string' ? options : options.purpose || 'attachment';
		const form = new FormData();
		form.append('file', file);
		form.append('purpose', purpose);
		return request('/upload', {
			method: 'POST',
			body: form
		});
	},
	adminUsers() {
		return request('/admin/users');
	},
	adminOverview() {
		return request('/admin/overview');
	},
	adminSiteSettings() {
		return request('/admin/site-settings');
	},
	listAdminRegisterLinks() {
		return request('/admin/register-links');
	},
	createAdminRegisterLink(payload) {
		return request('/admin/register-links', jsonOptions('POST', payload));
	},
	revokeAdminRegisterLink(inviteId) {
		return request(`/admin/register-links/${inviteId}`, {
			method: 'DELETE'
		});
	},
	updateAdminSiteSettings(payload) {
		return request('/admin/site-settings', jsonOptions('PATCH', payload));
	},
	createUser(payload) {
		return request('/admin/users', jsonOptions('POST', payload));
	},
	updateUser(userId, payload) {
		return request(`/admin/users/${userId}`, jsonOptions('PATCH', payload));
	},
	resetPassword(userId, password) {
		return request(
			`/admin/users/${userId}/reset-password`,
			jsonOptions('POST', { password })
		);
	},
	deleteUser(userId) {
		return request(`/admin/users/${userId}`, { method: 'DELETE' });
	},
	adminChannels() {
		return request('/admin/channels');
	},
	deleteChannel(channelId) {
		return request(`/admin/channels/${channelId}`, { method: 'DELETE' });
	},
	adminDms() {
		return request('/admin/dms');
	},
	adminDeleteDm(dmId) {
		return request(`/admin/dms/${dmId}`, { method: 'DELETE' });
	},
	adminDeleteMessage(messageId) {
		return request(`/admin/messages/${messageId}`, { method: 'DELETE' });
	},
	adminRoomMessages(kind, roomId, options) {
		const query = new URLSearchParams();
		if (options && typeof options === 'object') {
			for (const key of ['before', 'around', 'limit']) {
				if (options[key] !== undefined && options[key] !== null && options[key] !== '') {
					query.set(key, String(options[key]));
				}
			}
		} else if (options) {
			query.set('before', String(options));
		}
		const suffix = query.toString() ? `?${query.toString()}` : '';
		return request(`/admin/rooms/${kind}/${roomId}/messages${suffix}`);
	},
	searchMessages(params) {
		const query = new URLSearchParams();
		for (const [key, value] of Object.entries(params)) {
			if (value !== undefined && value !== null && value !== '') {
				query.set(key, String(value));
			}
		}
		return request(`/admin/messages/search?${query.toString()}`);
	},
	getRegisterInvite(token) {
		return request(`/register-links/${encodeURIComponent(token)}`);
	},
	registerWithInvite(token, payload) {
		return request(
			`/register-links/${encodeURIComponent(token)}/register`,
			jsonOptions('POST', payload)
		);
	}
};
