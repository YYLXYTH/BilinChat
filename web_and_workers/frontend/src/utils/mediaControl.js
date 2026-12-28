// Small adapter around the call media-session / exchange / media-control API.
// Keeping every call-scoped endpoint here makes it easy to align with the
// Worker implementation without touching the UI or the media engine.
//
// Contract:
//   POST /api/calls/:id/media-session            (user auth) -> { url, expiresAt, expiresIn }
//   POST /api/calls/media-session/exchange       (no auth)   { ticket } -> { authToken, call, ownName, ownUserId, meetingId, mediaControlToken, mediaControlExpiresAt }
//   GET  /api/calls/media-control/status         (X-Media-Control) -> { call, canEnd, ended }
//   POST /api/calls/media-control/leave          (X-Media-Control) -> { ok: true, call }
//   POST /api/calls/media-control/end            (X-Media-Control) -> { call } (403 unless creator/owner/admin)
// The authenticated chat overlay still ends calls with /api/calls/:id/end.
import { getStoredToken } from '../auth-storage.js';
import { parseTicketFromUrl } from './mediaErrors.js';

const API_PREFIX = '/api';

function makeError(message, { status = 0, code = '', network = false, payload = null } = {}) {
	const error = new Error(String(message || '请求失败'));
	error.status = Number(status) || 0;
	error.code = String(code || '');
	error.network = Boolean(network);
	error.payload = payload;
	return error;
}

async function readPayload(response) {
	try {
		const text = await response.text();
		if (!text) return null;
		try {
			return JSON.parse(text);
		} catch {
			return text;
		}
	} catch {
		return null;
	}
}

function errorFromResponse(response, payload) {
	const status = Number(response?.status || 0);
	const data = payload && typeof payload === 'object' ? payload : {};
	const message =
		(typeof data.error === 'string' && data.error) ||
		(typeof data.message === 'string' && data.message) ||
		(typeof payload === 'string' && payload) ||
		'请求失败';
	return makeError(message, {
		status,
		code: data.code || '',
		payload: data
	});
}

async function request(url, { method = 'POST', headers = {}, body, fetchImpl } = {}) {
	const init = {
		method,
		headers: { accept: 'application/json', ...headers }
	};
	if (body !== undefined) {
		init.headers['Content-Type'] = 'application/json';
		init.body = JSON.stringify(body);
	}
	let response;
	try {
		response = await (typeof fetchImpl === 'function' ? fetchImpl : fetch)(url, init);
	} catch {
		throw makeError('网络异常，无法连接服务器', { status: 0, network: true, code: 'NETWORK_ERROR' });
	}
	const payload = await readPayload(response);
	if (!response.ok) {
		throw errorFromResponse(response, payload);
	}
	return payload;
}

/** Exchange a one-time media ticket for a RealtimeKit authToken. Never sends a user session. */
export async function exchangeMediaTicket(ticket, { fetchImpl } = {}) {
	const clean = String(ticket || '').trim();
	if (!clean) {
		throw makeError('缺少通话凭证', { status: 400, code: 'TICKET_REQUIRED' });
	}
	const payload = await request(`${API_PREFIX}/calls/media-session/exchange`, {
		method: 'POST',
		body: { ticket: clean },
		fetchImpl
	});
	if (
		!payload ||
		typeof payload !== 'object' ||
		(!payload.authToken && !payload.mediaControlToken)
	) {
		throw makeError('通话凭证交换失败，请重试', { status: 502, code: 'MEDIA_EXCHANGE_INVALID' });
	}
	return payload;
}

/** Pull a ticket out of `{url}` (absolute or relative) or a direct `{ticket}`. */
export function extractTicket(payload) {
	if (!payload) return '';
	if (typeof payload === 'string') return parseTicketFromUrl(payload);
	if (typeof payload.ticket === 'string' && payload.ticket.trim()) return payload.ticket.trim();
	if (typeof payload.url === 'string') return parseTicketFromUrl(payload.url);
	return '';
}

/** Authenticated: mint a media-session entry URL for a call (used by the Web overlay). */
export async function createCallMediaSession(callId, { fetchImpl } = {}) {
	const id = Number(callId);
	if (!Number.isInteger(id) || id <= 0) {
		throw makeError('通话不存在', { status: 404, code: 'NOT_FOUND' });
	}
	const headers = {};
	const token = getStoredToken();
	if (token) headers.Authorization = `Bearer ${token}`;
	const payload = await request(`${API_PREFIX}/calls/${id}/media-session`, {
		method: 'POST',
		headers,
		fetchImpl
	});
	return payload || {};
}

/**
 * Authenticated Web flow: media-session -> ticket -> exchange.
 * Falls back to the legacy POST /api/calls/:id/token response shapes when the
 * media-session endpoint is not present, so the overlay keeps working with
 * older Workers and with token-first responses.
 */
export async function acquireCallSession(callId, { fetchImpl } = {}) {
	const id = Number(callId);
	let session = null;
	try {
		session = await createCallMediaSession(id, { fetchImpl });
	} catch (error) {
		const status = Number(error?.status || 0);
		const code = String(error?.code || '');
		if (status !== 404 && status !== 405 && code !== 'NOT_IMPLEMENTED' && code !== 'ROUTE_NOT_FOUND') {
			throw error;
		}
		session = null;
	}

	if (session) {
		if (session.authToken || session.mediaControlToken) {
			return {
				...session,
				...(session.authToken ? { authToken: String(session.authToken) } : {})
			};
		}
		const ticket = extractTicket(session);
		if (!ticket) {
			throw makeError('无法创建通话媒体会话，请稍后重试', {
				status: 502,
				code: 'MEDIA_SESSION_INVALID'
			});
		}
		const exchanged = await exchangeMediaTicket(ticket, { fetchImpl });
		return { ...exchanged, session };
	}

	// Legacy fallback: POST /api/calls/:id/token (authenticated).
	const headers = {};
	const token = getStoredToken();
	if (token) headers.Authorization = `Bearer ${token}`;
	const legacy = await request(`${API_PREFIX}/calls/${id}/token`, {
		method: 'POST',
		headers,
		fetchImpl
	});
	if (legacy && typeof legacy === 'object') {
		if (legacy.authToken || legacy.mediaControlToken) {
			return {
				...legacy,
				...(legacy.authToken ? { authToken: String(legacy.authToken) } : {})
			};
		}
		const legacyTicket = extractTicket(legacy);
		if (legacyTicket) {
			return await exchangeMediaTicket(legacyTicket, { fetchImpl });
		}
	}
	throw makeError('无法获取通话凭证，请稍后重试', { status: 502, code: 'CALL_MEDIA_ERROR' });
}

const CONTROL_ACTIONS = new Set(['status', 'leave', 'end']);

/**
 * Ticket-scoped media control. No user session is sent; authorization is the
 * X-Media-Control header only.
 */
export async function mediaControlRequest(action, mediaControlToken, { fetchImpl } = {}) {
	const key = String(action || '').toLowerCase();
	if (!CONTROL_ACTIONS.has(key)) {
		throw makeError('未知的通话控制操作', { status: 400, code: 'VALIDATION' });
	}
	const token = String(mediaControlToken || '').trim();
	if (!token) {
		throw makeError('通话控制凭证缺失', { status: 401, code: 'MEDIA_CONTROL_INVALID' });
	}
	return await request(`${API_PREFIX}/calls/media-control/${key}`, {
		method: key === 'status' ? 'GET' : 'POST',
		headers: { 'X-Media-Control': token },
		fetchImpl
	});
}

export function getMediaControlStatus(mediaControlToken, options = {}) {
	return mediaControlRequest('status', mediaControlToken, options);
}

export function leaveMediaControl(mediaControlToken, options = {}) {
	return mediaControlRequest('leave', mediaControlToken, options);
}

export function endMediaControl(mediaControlToken, options = {}) {
	return mediaControlRequest('end', mediaControlToken, options);
}
