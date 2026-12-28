import assert from 'node:assert/strict';
import test from 'node:test';
import {
	evaluateRecallPermission,
	RECALL_WINDOW_SECONDS
} from '../worker/src/recall-policy.js';

test('普通成员可在 2 分钟内撤回自己的消息', () => {
	assert.equal(RECALL_WINDOW_SECONDS, 120);
	assert.deepEqual(
		evaluateRecallPermission({ isSelf: true, isPrivileged: false, ageSeconds: 30 }),
		{ allowed: true, recalledBy: 'self' }
	);
	assert.deepEqual(
		evaluateRecallPermission({ isSelf: true, isPrivileged: false, ageSeconds: 120 }),
		{ allowed: true, recalledBy: 'self' }
	);
});

test('普通成员超过 2 分钟不能撤回自己的消息', () => {
	const result = evaluateRecallPermission({
		isSelf: true,
		isPrivileged: false,
		ageSeconds: 121
	});
	assert.equal(result.allowed, false);
	assert.equal(result.status, 403);
	assert.equal(result.code, 'RECALL_EXPIRED');
});

test('普通成员不能撤回他人的消息', () => {
	const result = evaluateRecallPermission({
		isSelf: false,
		isPrivileged: false,
		ageSeconds: 1
	});
	assert.equal(result.allowed, false);
	assert.equal(result.status, 403);
	assert.equal(result.code, 'FORBIDDEN');
});

test('管理员或群主可随时撤回任意成员的消息', () => {
	assert.deepEqual(
		evaluateRecallPermission({ isSelf: false, isPrivileged: true, ageSeconds: 999999 }),
		{ allowed: true, recalledBy: 'moderator' }
	);
	assert.deepEqual(
		evaluateRecallPermission({ isSelf: true, isPrivileged: true, ageSeconds: 999999 }),
		{ allowed: true, recalledBy: 'self' }
	);
});
