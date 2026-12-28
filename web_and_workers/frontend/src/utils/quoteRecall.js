// Recalled-quote helpers shared by the chat UI and unit tests.

export const RECALLED_QUOTE_TEXT = '原消息已被撤回';

/**
 * A reply quote whose original message was recalled/soft-deleted. The server
 * hydrates reads with this shape; the client applies the same shape locally
 * when a message_deleted event arrives so existing bubbles update live.
 */
export function recalledQuote(quote) {
	if (!quote || typeof quote !== 'object') {
		return null;
	}
	return {
		...quote,
		recalled: true,
		content: '',
		attachment: null
	};
}

/**
 * Mark every local reply quote referencing `deletedId` as recalled.
 * The original may be quoted from ANY room (server resolveQuote only checks
 * view access, not same-room), so never filter by room here.
 * Returns a new array when anything changed, otherwise null.
 */
export function markRecalledQuotes(messages, deletedId) {
	const id = Number(deletedId);
	if (!Number.isSafeInteger(id) || id <= 0 || !Array.isArray(messages)) {
		return null;
	}
	let changed = false;
	const next = messages.map((message) => {
		const quote = message?.quote;
		if (
			quote &&
			typeof quote === 'object' &&
			quote.kind === 'reply' &&
			Number(quote.messageId) === id &&
			!quote.recalled
		) {
			changed = true;
			return { ...message, quote: recalledQuote(quote) };
		}
		return message;
	});
	return changed ? next : null;
}

/**
 * Human text for a reply quote preview: recalled originals never leak their
 * stored snapshot content/attachment.
 */
export function replyQuotePreviewText(quote) {
	if (!quote || typeof quote !== 'object') {
		return '';
	}
	if (quote.recalled) {
		return RECALLED_QUOTE_TEXT;
	}
	const content = String(quote.content || '').trim();
	const attachment = quote.attachment;
	if (attachment && typeof attachment === 'object') {
		const label = `${String(attachment.type || '').toLowerCase().startsWith('image/') ? '[图片]' : '[文件]'} ${attachment.name || ''}`.trim();
		if (content && label) {
			return `${content} ${label}`;
		}
		return content || label || '（无消息内容）';
	}
	return content || '（无消息内容）';
}
