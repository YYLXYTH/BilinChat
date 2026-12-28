import assert from 'node:assert/strict';
import test from 'node:test';
import {
	MESSAGE_EDIT_WINDOW_SECONDS,
	evaluateEditPermission
} from '../worker/src/api/extras.js';
import {
	RECALL_WINDOW_SECONDS,
	evaluateRecallPermission
} from '../worker/src/recall-policy.js';

test('recall policy: 2 minutes boundary and moderator override', () => {
	assert.equal(RECALL_WINDOW_SECONDS, 120);
	assert.equal(
		evaluateRecallPermission({ isSelf: true, isPrivileged: false, ageSeconds: 120 }).allowed,
		true
	);
	assert.equal(
		evaluateRecallPermission({ isSelf: true, isPrivileged: false, ageSeconds: 121 }).code,
		'RECALL_EXPIRED'
	);
	assert.equal(
		evaluateRecallPermission({ isSelf: false, isPrivileged: false, ageSeconds: 5 }).code,
		'FORBIDDEN'
	);
	assert.equal(
		evaluateRecallPermission({ isSelf: false, isPrivileged: true, ageSeconds: 999999 }).allowed,
		true
	);
});

test('edit policy: 15 minutes for self, any time for moderators', () => {
	assert.equal(MESSAGE_EDIT_WINDOW_SECONDS, 900);
	assert.equal(
		evaluateEditPermission({ isSelf: true, isPrivileged: false, ageSeconds: 900 }).allowed,
		true
	);
	assert.equal(
		evaluateEditPermission({ isSelf: true, isPrivileged: false, ageSeconds: 901 }).code,
		'EDIT_EXPIRED'
	);
	assert.equal(
		evaluateEditPermission({ isSelf: false, isPrivileged: true, ageSeconds: 99999 }).allowed,
		true
	);
});
