// Pure media/ticket error classification shared by the call overlay and the
// media control adapter. No DOM / SDK imports so it can be unit-tested with
// `node --test`.

/** Only a Worker 503 with code CALL_NOT_CONFIGURED may enter state-only mode. */
export function isCallNotConfigured(error) {
	return Number(error?.status) === 503 && String(error?.code || '') === 'CALL_NOT_CONFIGURED';
}

/** Pull `ticket` out of an absolute/relative URL string (or a raw ticket). */
export function parseTicketFromUrl(input) {
	const raw = String(input || '').trim();
	if (!raw) return '';
	try {
		const url = new URL(raw, 'http://local.invalid');
		const ticket = url.searchParams.get('ticket');
		if (ticket) return ticket.trim();
	} catch {
		// fall through to manual parsing
	}
	const match = /[?&]ticket=([^&#\s]+)/.exec(raw);
	if (match) {
		try {
			return decodeURIComponent(match[1]).trim();
		} catch {
			return match[1].trim();
		}
	}
	return '';
}

export function normalizeMediaKind(kind) {
	const value = String(kind || '').toLowerCase();
	if (value === 'mic' || value === 'microphone' || value === 'audio') return 'audio';
	if (value === 'camera' || value === 'video') return 'video';
	if (value === 'screenshare' || value === 'screen-share' || value === 'screen' || value === 'share') {
		return 'screen';
	}
	return value || 'audio';
}

const DENIED_CODES = new Set([
	'DENIED',
	'PERMISSION_DENIED',
	'SYSTEM_DENIED',
	'NOT_ALLOWED',
	'NOTALLOWEDERROR',
	'PERMISSIONDENIEDERROR',
	'SECURITYERROR',
	'PERMISSION'
]);
const CANCEL_CODES = new Set([
	'CANCELED',
	'CANCELLED',
	'ABORT',
	'ABORTERROR',
	'USER_CANCELLED',
	'USER_CANCELED'
]);
const NO_DEVICE_CODES = new Set([
	'NO_DEVICES_AVAILABLE',
	'NO_DEVICE',
	'NOT_FOUND',
	'NOTFOUNDERROR',
	'DEVICESNOTFOUNDERROR',
	'OVERCONSTRAINEDERROR'
]);
const BUSY_CODES = new Set([
	'COULD_NOT_START',
	'NOT_READABLE',
	'NOTREADABLEERROR',
	'TRACKSTARTERROR',
	'TRACK_START_ERROR'
]);

function readCode(error) {
	if (typeof error === 'string') return error.toUpperCase();
	return String(error?.code || error?.name || '').toUpperCase();
}

/**
 * Map an SDK `mediaPermissionError` message / DOMException / thrown error to a
 * short, retryable inline message. Never claims a device is on.
 * Returns { kind, reason, text, retryable, denied }.
 */
export function classifyMediaError(kind, error) {
	const normalized = normalizeMediaKind(kind);
	const code = readCode(error);
	const rawMessage = typeof error === 'string' ? '' : String(error?.message || '');
	const message = rawMessage.toLowerCase();
	const denied =
		DENIED_CODES.has(code) || /denied|not allowed|permission|未授权|权限/.test(message);
	const cancelled =
		CANCEL_CODES.has(code) || /cancel|abort|取消/.test(message) || rawMessage.includes('取消');
	const noDevice = NO_DEVICE_CODES.has(code) || /not found|no device|requested device/.test(message);
	const busy =
		BUSY_CODES.has(code) ||
		/could not start|not readable|in use|start.*track|占用/.test(message);

	if (normalized === 'audio') {
		if (denied) {
			return { kind: normalized, reason: 'denied', denied: true, retryable: true, text: '麦克风未授权，点击重试' };
		}
		if (noDevice) {
			return { kind: normalized, reason: 'no-device', denied: false, retryable: true, text: '未检测到麦克风，请检查设备后重试' };
		}
		if (busy) {
			return { kind: normalized, reason: 'busy', denied: false, retryable: true, text: '麦克风被占用或无法启动，点击重试' };
		}
		return { kind: normalized, reason: 'failed', denied: false, retryable: true, text: '麦克风开启失败，点击重试' };
	}

	if (normalized === 'video') {
		if (denied) {
			return { kind: normalized, reason: 'denied', denied: true, retryable: true, text: '摄像头未授权，点击重试' };
		}
		if (noDevice) {
			return { kind: normalized, reason: 'no-device', denied: false, retryable: true, text: '未检测到摄像头，请检查设备后重试' };
		}
		if (busy) {
			return { kind: normalized, reason: 'busy', denied: false, retryable: true, text: '摄像头被占用或无法启动，点击重试' };
		}
		return { kind: normalized, reason: 'failed', denied: false, retryable: true, text: '摄像头开启失败，点击重试' };
	}

	if (normalized === 'screen') {
		if (cancelled) {
			return { kind: normalized, reason: 'cancelled', denied: false, retryable: true, text: '已取消屏幕共享，点击重试' };
		}
		if (denied) {
			return { kind: normalized, reason: 'denied', denied: true, retryable: true, text: '屏幕共享未授权，点击重试' };
		}
		if (noDevice) {
			return { kind: normalized, reason: 'no-device', denied: false, retryable: true, text: '未找到可共享的屏幕，点击重试' };
		}
		return { kind: normalized, reason: 'failed', denied: false, retryable: true, text: '屏幕共享失败，点击重试' };
	}

	return { kind: normalized, reason: 'failed', denied, retryable: true, text: rawMessage || '媒体操作失败，点击重试' };
}

const CALL_ENDED_CODES = new Set(['CALL_ENDED', 'NOT_FOUND', 'CALL_NOT_FOUND']);
const RECOVERABLE_SFU_CODES = new Set([
	'SFU_SESSION_STALE',
	'SFU_SESSION_RECOVERING',
	'CALL_MEDIA_RECOVERING',
	'SFU_SESSION_DISCONNECTED',
	'MEDIA_RECOVERING',
	'CALL_MEDIA_UNAVAILABLE',
	'CALL_MEDIA_ERROR'
]);

function readErrorMessage(error) {
	if (typeof error === 'string') return error.trim();
	if (!error || typeof error !== 'object') return '';
	return String(error.message || error.error || error.payload?.error || error.payload?.message || '').trim();
}

/**
 * Only an explicit server-side call termination (404 / CALL_ENDED / NOT_FOUND)
 * counts as "call ended". Generic 409s (e.g. SFU_SESSION_STALE) never do.
 */
export function isCallEndedError(error) {
	if (!error || typeof error !== 'object') return false;
	const status = Number(error.status || 0);
	const code = String(error.code || '').toUpperCase();
	// Generic 409 alone is NOT terminal (it also covers SFU_SESSION_STALE and
	// transient media conflicts); require an explicit ended code or 404.
	return status === 404 || CALL_ENDED_CODES.has(code);
}

/** Recoverable underlying SFU session / PeerConnection interruption. */
export function isRecoverableSfuError(error) {
	const code = String((typeof error === 'object' && error?.code) || '').toUpperCase();
	const rawCode = String((typeof error === 'object' && error?.payload?.code) || '').toUpperCase();
	const message = readErrorMessage(error);
	if (RECOVERABLE_SFU_CODES.has(code) || RECOVERABLE_SFU_CODES.has(rawCode)) {
		// CALL_MEDIA_ERROR is generic on the Worker; still recoverable unless the
		// message explicitly says the call ended (CALL_ENDED code is checked apart).
		return code !== 'CALL_ENDED';
	}
	return /session appears to be disconnected|peerconnection is connected|peerconnection.*(?:disconnected|closed|failed)|媒体连接中断/i.test(
		message
	);
}

/**
 * Classify an SFU join / sync / publish / renegotiate failure for the call UI.
 * Never surfaces raw English SFU sentences as the primary message and never
 * reports recoverable session drops as an ended call.
 */
export function classifySfuError(error) {
	const detail = readErrorMessage(error);
	const code = String(error?.code || '').toUpperCase();
	if (isCallEndedError(error)) {
		return {
			kind: 'ended',
			phase: 'ended',
			text: '通话已结束',
			detail: '',
			retryable: false,
			ended: true
		};
	}
	if (code === 'CALL_NOT_CONFIGURED') {
		return {
			kind: 'not-configured',
			phase: 'error',
			text: '通话媒体服务尚未配置',
			detail,
			retryable: false,
			ended: false
		};
	}
	if (isRecoverableSfuError(error)) {
		return {
			kind: 'recovering',
			phase: 'reconnecting',
			text: '媒体连接中断，正在自动恢复…',
			detail,
			retryable: true,
			ended: false
		};
	}
	const status = Number(error?.status || 0);
	const network = Boolean(error?.network) || status === 0;
	if (network || status >= 500) {
		return {
			kind: 'reconnecting',
			phase: 'reconnecting',
			text: '连接波动，正在重新同步通话…',
			detail,
			retryable: true,
			ended: false
		};
	}
	return {
		kind: 'error',
		phase: 'error',
		text: status === 401 || status === 403 ? '通话凭证已失效或无权限，请重新加入' : '媒体连接失败，请重试连接',
		detail,
		retryable: true,
		ended: false
	};
}

const TICKET_EXPIRED_CODES = new Set([
	'TICKET_EXPIRED',
	'MEDIA_TICKET_EXPIRED',
	'MEDIA_SESSION_EXPIRED',
	'TICKET_USED',
	'TICKET_REUSED',
	'TICKET_CONSUMED',
	'INVALID_TICKET',
	'TICKET_INVALID',
	'TICKET_NOT_FOUND',
	'MEDIA_SESSION_INVALID',
	'MEDIA_SESSION_USED',
	'MEDIA_CONTROL_EXPIRED',
	'MEDIA_CONTROL_INVALID'
]);

/**
 * Turn a media-session exchange / media-control failure into page copy.
 * Returns { kind, title, message, hint, retryable }.
 */
export function classifyTicketError(error) {
	const status = Number(error?.status || 0);
	const code = String(error?.code || '').toUpperCase();
	const rawMessage = String(error?.message || '').trim();
	const network = Boolean(error?.network) || status === 0;

	if (code === 'CALL_ENDED') {
		return {
			kind: 'ended',
			title: '通话已结束',
			message: '本次通话已经结束，无法继续加入。',
			hint: '',
			retryable: false
		};
	}
	if (code === 'CALL_NOT_CONFIGURED') {
		return {
			kind: 'not-configured',
			title: '通话服务暂不可用',
			message: '通话媒体服务尚未配置，请联系管理员后再试。',
			hint: '',
			retryable: false
		};
	}
	if (TICKET_EXPIRED_CODES.has(code) || status === 410) {
		return {
			kind: 'ticket-expired',
			title: '通话凭证已失效',
			message: rawMessage || '该通话凭证已过期或已被使用。',
			hint: '请返回发起通话的设备，重新点击“加入通话”获取新的凭证；每次凭证仅可使用一次。',
			retryable: false
		};
	}
	if (isRecoverableSfuError(error)) {
		return {
			kind: 'recovering',
			title: '媒体连接中断',
			message: '媒体连接中断，正在自动恢复…',
			hint: '你可以等待自动恢复，或点击重试连接。',
			retryable: true
		};
	}
	if (status === 404) {
		return {
			kind: 'ticket-invalid',
			title: '通话凭证无效',
			message: rawMessage || '未找到对应的通话或凭证。',
			hint: '请确认链接完整，或返回原设备重新获取通话入口。',
			retryable: false
		};
	}
	if (status === 401 || status === 403) {
		const ticketScoped = /TICKET|SESSION|TOKEN|CONTROL/.test(code);
		return {
			kind: ticketScoped ? 'ticket-expired' : 'forbidden',
			title: ticketScoped ? '通话凭证已失效' : '无法加入该通话',
			message: rawMessage || (ticketScoped ? '该通话凭证已过期或已被使用。' : '你没有权限加入该通话。'),
			hint: ticketScoped
				? '请返回发起通话的设备，重新点击“加入通话”获取新的凭证；每次凭证仅可使用一次。'
				: '请确认你仍在通话所在会话中，或联系通话发起人重新邀请。',
			retryable: false
		};
	}
	if (status === 409) {
		return {
			kind: 'ended',
			title: '通话已结束',
			message: rawMessage || '本次通话已经结束。',
			hint: '',
			retryable: false
		};
	}
	if (status === 429) {
		return {
			kind: 'rate-limited',
			title: '操作过于频繁',
			message: rawMessage || '请求过于频繁，请稍后再试。',
			hint: '请稍等片刻后点击重试。',
			retryable: true
		};
	}
	if (network || status >= 500) {
		return {
			kind: 'network',
			title: '连接通话服务失败',
			message: rawMessage || '网络异常或通话服务暂时不可用。',
			hint: '请检查网络连接后点击重试；若凭证已使用，请返回原设备重新获取入口。',
			retryable: true
		};
	}
	return {
		kind: 'unknown',
		title: '加入通话失败',
		message: rawMessage || '发生未知错误，请稍后重试。',
		hint: '若多次失败，请返回原设备重新获取通话入口。',
		retryable: true
	};
}

/** Map an SDK roomLeft state to inline copy + whether reconnecting can help. */
export function describeRoomLeft(state) {
	const value = String(state || 'left');
	if (value === 'ended') {
		return { kind: 'ended', text: '通话已结束', retryable: false };
	}
	if (value === 'kicked') {
		return { kind: 'kicked', text: '你已被移出通话', retryable: false };
	}
	if (value === 'rejected') {
		return { kind: 'rejected', text: '主持人拒绝了你的加入请求', retryable: false };
	}
	if (value === 'disconnected' || value === 'failed') {
		return { kind: 'disconnected', text: '与通话服务的连接已断开，请重试', retryable: true };
	}
	if (value === 'connected-meeting') {
		return { kind: 'moved', text: '通话已转移到其他会议', retryable: false };
	}
	return { kind: 'left', text: '你已离开通话', retryable: false };
}
