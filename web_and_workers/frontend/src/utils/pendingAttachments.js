// Pure helpers for the composer pending-attachment tray and its send plan.
// Selecting / pasting files only stages + uploads them here; nothing is sent
// until the user explicitly presses Send.

export const MAX_PENDING_ATTACHMENTS = 20;

export function isPendingUploading(item) {
	return item?.status === 'uploading' || item?.status === 'queued';
}

export function hasUploadingAttachments(items) {
	return Array.isArray(items) && items.some(isPendingUploading);
}

export function summarizePendingAttachments(items) {
	const list = Array.isArray(items) ? items : [];
	let uploading = 0;
	let failed = 0;
	let ready = 0;
	for (const item of list) {
		if (isPendingUploading(item)) uploading += 1;
		else if (item?.status === 'failed') failed += 1;
		else if (item?.status === 'ready' && item?.attachment) ready += 1;
	}
	return {
		total: list.length,
		uploading,
		failed,
		ready,
		hasUploading: uploading > 0,
		blockReason: uploading > 0 ? '附件上传中…' : ''
	};
}

/**
 * Build the ordered list of message payloads for a manual Send.
 * - Uploading items block the whole send with `附件上传中…`.
 * - Each staged (ready) attachment becomes its own message, in order.
 * - Text (`content`), reply `quote` and mention flags are attached ONLY to the
 *   FIRST attachment message; subsequent attachment messages are pure.
 * - Failed items are NOT sent and stay in the tray for retry/remove.
 * - With 0 ready items and non-empty text, builds 1 normal text message.
 */
export function buildPendingSendPlan({
	items = [],
	content = '',
	quote = null,
	optimisticQuote,
	mentionAll = false,
	mentionUserIds = []
} = {}) {
	const list = Array.isArray(items) ? items : [];
	const summary = summarizePendingAttachments(list);
	if (summary.uploading > 0) {
		return { ok: false, reason: '附件上传中…', messages: [] };
	}
	const trimmed = String(content || '').trim();
	const readyItems = list.filter((item) => item?.status === 'ready' && item?.attachment);
	const mentions = Array.isArray(mentionUserIds) ? mentionUserIds.slice() : [];
	if (readyItems.length === 0) {
		if (!trimmed && !quote) {
			return { ok: false, reason: '', messages: [] };
		}
		return {
			ok: true,
			reason: '',
			messages: [
				{
					itemId: null,
					attachment: null,
					content: trimmed,
					quote: quote || null,
					optimisticQuote: optimisticQuote !== undefined ? optimisticQuote : quote || null,
					mentionAll: Boolean(mentionAll),
					mentionUserIds: mentions
				}
			]
		};
	}
	return {
		ok: true,
		reason: '',
		messages: readyItems.map((item, index) => ({
			itemId: item.id,
			attachment: item.attachment,
			content: index === 0 ? trimmed : '',
			quote: index === 0 ? quote || null : null,
			optimisticQuote: index === 0 ? (optimisticQuote !== undefined ? optimisticQuote : quote || null) : null,
			mentionAll: index === 0 ? Boolean(mentionAll) : false,
			mentionUserIds: index === 0 ? mentions : []
		}))
	};
}

export function formatPendingBytes(size) {
	const bytes = Number(size || 0);
	if (!Number.isFinite(bytes) || bytes <= 0) return '';
	if (bytes < 1024) return `${bytes} B`;
	if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(bytes < 10240 ? 1 : 0)} KB`;
	return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}
