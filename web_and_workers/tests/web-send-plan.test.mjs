import test from 'node:test';
import assert from 'node:assert/strict';

import { pendingSendBlockReason, planComposerSend } from '../frontend/src/utils/sendPlan.js';
import { markRecalledQuotes, recalledQuote, replyQuotePreviewText, RECALLED_QUOTE_TEXT } from '../frontend/src/utils/quoteRecall.js';

test('planComposerSend: 3 attachments fan out into 3 messages with text and quote only on the first', () => {
	const attachments = [
		{ name: 'a.png', url: '/u/a' },
		{ name: 'b.pdf', url: '/u/b' },
		{ name: 'c.txt', url: '/u/c' }
	];
	const quote = { kind: 'reply', messageId: 42, content: 'hello' };
	const plan = planComposerSend({
		content: '  看图  ',
		quote,
		mentionAll: true,
		mentionUserIds: [3, 4],
		attachments
	});
	assert.equal(plan.length, 3);
	assert.deepEqual(plan[0], {
		content: '看图',
		attachment: attachments[0],
		quote,
		mentionAll: true,
		mentionUserIds: [3, 4]
	});
	assert.equal(plan[1].content, '');
	assert.equal(plan[1].quote, null);
	assert.equal(plan[1].mentionAll, false);
	assert.deepEqual(plan[1].mentionUserIds, []);
	assert.equal(plan[1].attachment, attachments[1]);
	assert.equal(plan[2].content, '');
	assert.equal(plan[2].quote, null);
	assert.equal(plan[2].attachment, attachments[2]);
});

test('planComposerSend: text-only and empty submits, and pending block reasons', () => {
	assert.equal(planComposerSend({ content: '  ' }).length, 0);
	const textOnly = planComposerSend({ content: 'hi' });
	assert.equal(textOnly.length, 1);
	assert.equal(textOnly[0].attachment, null);
	const quoteOnly = planComposerSend({ content: '', quote: { kind: 'reply', messageId: 9 } });
	assert.equal(quoteOnly.length, 1);

	assert.equal(pendingSendBlockReason([]), '');
	assert.equal(pendingSendBlockReason([{ status: 'ready' }]), '');
	assert.match(pendingSendBlockReason([{ status: 'uploading' }, { status: 'ready' }]), /上传中/);
	assert.match(pendingSendBlockReason([{ status: 'failed' }, { status: 'ready' }]), /失败/);
});

test('quote recall: markRecalledQuotes strips snapshot content/attachment across rooms and clears nothing else', () => {
	const attachment = { name: 'secret.png', type: 'image/png' };
	const messages = [
		{ id: 10, quote: { kind: 'reply', messageId: 99, content: 'secret text', attachment } },
		{ id: 11, quote: { kind: 'reply', messageId: 100, content: 'other', attachment: null } },
		{ id: 12, quote: { kind: 'forward', messageIds: [99], items: [{ content: 'snapshot' }] } },
		{ id: 13, quote: null }
	];
	const next = markRecalledQuotes(messages, 99);
	assert.ok(next);
	assert.equal(next[0].quote.recalled, true);
	assert.equal(next[0].quote.content, '');
	assert.equal(next[0].quote.attachment, null);
	assert.equal(replyQuotePreviewText(next[0].quote), RECALLED_QUOTE_TEXT);
	// Forward snapshot is NOT a reply quote and must stay untouched.
	assert.equal(next[2].quote, messages[2].quote);
	assert.equal(next[1].quote.content, 'other');

	// Idempotent: second pass reports no change.
	assert.equal(markRecalledQuotes(next, 99), null);
	assert.equal(recalledQuote(null), null);
});
