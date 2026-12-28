// Pure helpers for the composer send flow. Kept free of Vue imports so they
// can be unit-tested with node --test directly.

/**
 * Build the per-message send plan for a composer submit.
 *
 * Rules (aligned with the Flutter client):
 * - With N staged attachments the submit fans out into N messages; every
 *   attachment becomes its own message.
 * - Text, quote and mention flags ride ONLY on the first attachment message;
 *   the remaining attachment messages are sent bare (no content, no quote).
 * - With zero staged attachments this is a single normal text/quote message.
 * - Empty plan (nothing to send) returns [].
 *
 * `attachments` items must already be in a ready-to-send state; callers are
 * responsible for blocking send while uploads are in-flight or failed.
 */
export function planComposerSend({
	content = '',
	quote = null,
	mentionAll = false,
	mentionUserIds = [],
	attachments = []
} = {}) {
	const text = String(content ?? '').trim();
	const normalizedQuote = quote || null;
	const ids = Array.isArray(mentionUserIds)
		? mentionUserIds.map((id) => Number(id)).filter((id) => Number.isSafeInteger(id) && id > 0)
		: [];
	const list = (attachments || []).filter(Boolean);

	if (!list.length) {
		if (!text && !normalizedQuote) {
			return [];
		}
		return [
			{
				content: text,
				attachment: null,
				quote: normalizedQuote,
				mentionAll: Boolean(mentionAll),
				mentionUserIds: ids
			}
		];
	}

	return list.map((attachment, index) => ({
		content: index === 0 ? text : '',
		attachment,
		quote: index === 0 ? normalizedQuote : null,
		mentionAll: index === 0 ? Boolean(mentionAll) : false,
		mentionUserIds: index === 0 ? ids : []
	}));
}

/**
 * Whether a staged-attachment submit must be blocked right now.
 * Returns '' when sending may proceed, otherwise a user-facing reason.
 */
export function pendingSendBlockReason(pendingAttachments) {
	const list = pendingAttachments || [];
	if (list.some((item) => item?.status === 'uploading')) {
		return '附件上传中，请稍候。';
	}
	if (list.some((item) => item?.status === 'failed')) {
		return '请先移除上传失败的附件。';
	}
	return '';
}
