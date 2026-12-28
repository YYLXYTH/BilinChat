import assert from 'node:assert/strict';
import test from 'node:test';
import {
	createSession,
	getSession,
	hashPassword,
	isAdminUser,
	isValidUsername,
	normalizeUsername,
	validateNewPassword,
	verifyPassword
} from '../worker/src/auth.js';

test('normalizeUsername trims and lowercases', () => {
	assert.equal(normalizeUsername('  Alice  '), 'alice');
	assert.equal(normalizeUsername(null), '');
	assert.equal(normalizeUsername(undefined), '');
});

test('isValidUsername allows 1-32 safe characters and rejects spaces/symbols', () => {
	assert.equal(isValidUsername('admin'), true);
	assert.equal(isValidUsername('用户_01.x-y'), true);
	assert.equal(isValidUsername(''), false);
	assert.equal(isValidUsername('   '), false);
	assert.equal(isValidUsername('a'.repeat(33)), false);
	assert.equal(isValidUsername('bad name'), false);
	assert.equal(isValidUsername('bad/name'), false);
	assert.equal(isValidUsername('<script>'), false);
});

test('validateNewPassword enforces 6-128 characters', () => {
	assert.match(validateNewPassword('12345'), /6/);
	assert.equal(validateNewPassword('123456'), '');
	assert.equal(validateNewPassword('x'.repeat(128)), '');
	assert.match(validateNewPassword('x'.repeat(129)), /128/);
	assert.match(validateNewPassword(''), /6/);
});

test('admin flag is determined only by users.is_admin', () => {
	assert.equal(isAdminUser({ username: 'OPS', is_admin: 1 }), true);
	assert.equal(isAdminUser({ username: 'admin', is_admin: 0 }), false);
	assert.equal(isAdminUser({ username: 'bob', is_admin: 1 }), true);
	assert.equal(isAdminUser({ username: 'bob', is_admin: 0 }), false);
	assert.equal(isAdminUser({ username: 'rootadmin' }), false);
});

test('sessions expose isAdmin and pushIncludePreview with safe defaults', async () => {
	const store = new Map();
	const env = {
		SESSIONS: {
			async put(key, value) {
				store.set(key, value);
			},
			async get(key) {
				return store.get(key) || null;
			},
			async delete(key) {
				store.delete(key);
			}
		}
	};

	const adminSession = await createSession(env, {
		id: 1,
		username: 'alice',
		display_name: 'Alice',
		session_version: 0,
		is_admin: 1,
		push_include_preview: 0
	});
	assert.equal(adminSession.isAdmin, true);
	assert.equal(adminSession.pushIncludePreview, false);
	assert.equal((await getSession(env, adminSession.token)).pushIncludePreview, false);

	const memberSession = await createSession(env, {
		id: 2,
		username: 'bob',
		display_name: 'Bob'
	});
	assert.equal(memberSession.isAdmin, false);
	assert.equal(memberSession.pushIncludePreview, true);

	store.set('legacy-token', JSON.stringify({ token: 'legacy-token', userId: 2, username: 'bob' }));
	const legacy = await getSession(env, 'legacy-token');
	assert.equal(legacy.isAdmin, false);
	assert.equal(legacy.pushIncludePreview, true);
});

test('PBKDF2 password hash and verify roundtrip', async () => {
	const { hash, salt } = await hashPassword('correct-horse-battery');
	assert.equal(await verifyPassword('correct-horse-battery', hash, salt), true);
	assert.equal(await verifyPassword('wrong-password', hash, salt), false);
});
