import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
	classifySfuError,
	classifyTicketError,
	isCallEndedError,
	isRecoverableSfuError
} from '../frontend/src/utils/mediaErrors.js';

function makeError(message, { status = 0, code = '' } = {}) {
	const error = new Error(message);
	error.status = status;
	error.code = code;
	return error;
}

test('SFU session disconnected PeerConnection messages are recoverable, never ended', () => {
	const raw =
		'通话媒体服务错误：Session appears to be disconnected. Please check if the PeerConnection is connected.';
	const err = makeError(raw, { status: 502, code: 'CALL_MEDIA_ERROR' });

	assert.equal(isCallEndedError(err), false);
	assert.equal(isRecoverableSfuError(err), true);

	const view = classifySfuError(err);
	assert.equal(view.ended, false);
	assert.equal(view.kind, 'recovering');
	assert.equal(view.phase, 'reconnecting');
	assert.equal(view.retryable, true);
	assert.equal(view.text, '媒体连接中断，正在自动恢复…');
	assert.ok(!view.text.includes('Session appears'));
	assert.ok(!view.text.includes('PeerConnection'));
	// Raw detail is preserved separately (for small print / console only).
	assert.ok(view.detail.includes('Session appears to be disconnected'));

	// Also when the backend passes it through with a 409 without a code.
	const bare409 = makeError(raw, { status: 409 });
	assert.equal(isCallEndedError(bare409), false);
	assert.equal(classifySfuError(bare409).kind, 'recovering');

	// String error form.
	assert.equal(isRecoverableSfuError('Session appears to be disconnected.'), true);
});

test('recoverable SFU error codes map to recovering and retryable', () => {
	for (const code of [
		'SFU_SESSION_STALE',
		'SFU_SESSION_RECOVERING',
		'CALL_MEDIA_RECOVERING'
	]) {
		const err = makeError('通话媒体会话已失效，请重新加入', { status: 409, code });
		assert.equal(isCallEndedError(err), false, `${code} must not end call`);
		const view = classifySfuError(err);
		assert.equal(view.ended, false, `${code} must not be ended`);
		assert.equal(view.phase, 'reconnecting');
		assert.equal(view.retryable, true);
		assert.equal(view.text, '媒体连接中断，正在自动恢复…');
	}
});

test('only explicit termination (404 / CALL_ENDED / NOT_FOUND) ends the call', () => {
	const endedByCode = classifySfuError(makeError('通话已结束', { status: 409, code: 'CALL_ENDED' }));
	assert.equal(endedByCode.phase, 'ended');
	assert.equal(endedByCode.ended, true);
	assert.equal(endedByCode.retryable, false);
	assert.equal(endedByCode.text, '通话已结束');

	const notFound = classifySfuError(makeError('通话不存在', { status: 404, code: 'NOT_FOUND' }));
	assert.equal(notFound.ended, true);

	const http404 = classifySfuError(makeError('Not Found', { status: 404 }));
	assert.equal(http404.ended, true);

	// Generic 409 without CALL_ENDED is NOT treated as call ended.
	const generic409 = classifySfuError(makeError('Conflict', { status: 409, code: 'CONFLICT' }));
	assert.equal(generic409.ended, false);
	assert.equal(isCallEndedError(makeError('Conflict', { status: 409 })), false);

	// CALL_NOT_CONFIGURED is a service config state, not "通话已结束".
	const unconfigured = classifySfuError(
		makeError('通话服务尚未配置', { status: 503, code: 'CALL_NOT_CONFIGURED' })
	);
	assert.equal(unconfigured.kind, 'not-configured');
	assert.equal(unconfigured.ended, false);
});

test('transient network / 5xx sync failures recover without raw English text', () => {
	const err = makeError('fetch failed', { status: 0 });
	err.network = true;
	const view = classifySfuError(err);
	assert.equal(view.phase, 'reconnecting');
	assert.equal(view.ended, false);
	assert.equal(view.text, '连接波动，正在重新同步通话…');
});

test('classifyTicketError never turns recoverable SFU errors into ended calls', () => {
	const recoverable = classifyTicketError(
		makeError('Session appears to be disconnected. Please check if the PeerConnection is connected.', {
			status: 502,
			code: 'CALL_MEDIA_ERROR'
		})
	);
	assert.equal(recoverable.kind, 'recovering');
	assert.equal(recoverable.retryable, true);
	assert.equal(recoverable.message, '媒体连接中断，正在自动恢复…');
});

test('/media-call never renders standalone media page and no browser-window prompt remains', () => {
	const root = fileURLToPath(new URL('../frontend/src', import.meta.url));
	const routerSource = readFileSync(`${root}/router.js`, 'utf8');
	assert.ok(!routerSource.includes('MediaCallPage'));
	assert.match(routerSource, /path:\s*'\/media-call'[\s\S]*?redirect:\s*\{\s*name:\s*'chat'\s*\}/);

	const css = readFileSync(`${root}/styles/flat/call.css`, 'utf8');
	assert.ok(!css.includes('BilinChat flat dark call UI'));
	assert.ok(!css.includes('#121722;'), 'call panel variables must not be hardcoded dark hex');
	assert.ok(css.includes('--call-panel: var(--bg-surface'), 'call panel must use theme surface variable');
	assert.ok(css.includes('html[data-theme="dark"] .call-overlay'), 'dark theme override must exist');

	const chatCss = readFileSync(`${root}/styles/flat/chat.css`, 'utf8');
	const callOverlaySection = chatCss.slice(chatCss.indexOf('.call-overlay {'));
	assert.ok(!callOverlaySection.includes('color: #f8fafc;'), 'chat.css overlay text must use theme vars');
});
