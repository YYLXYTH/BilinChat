import assert from 'node:assert/strict';
import test from 'node:test';
import {
	isKeyReferenced,
	isValidStorageKey,
	scheduleR2Delete,
	validateAvatarKey,
	validateMessageAttachment
} from '../worker/src/files.js';

test('isValidStorageKey enforces safe attachment/avatar prefixes', () => {
	assert.equal(isValidStorageKey('attachments/2026/12/a.png'), true);
	assert.equal(isValidStorageKey('attachments/2026/12/a.png', 'attachments'), true);
	assert.equal(isValidStorageKey('avatars/1/a.webp', 'avatars'), true);
	assert.equal(isValidStorageKey('avatars/1/a.webp', 'attachments'), false);
	assert.equal(isValidStorageKey('../secret', 'attachments'), false);
	assert.equal(isValidStorageKey('attachments/../secret', 'attachments'), false);
	assert.equal(isValidStorageKey('attachments//a.png'), false);
	assert.equal(isValidStorageKey('/attachments/a.png'), false);
	assert.equal(isValidStorageKey('other/a.png'), false);
	assert.equal(isValidStorageKey(123), false);
});

test('validateMessageAttachment and validateAvatarKey check R2 head and uploader', async () => {
	const objects = new Map([
		['attachments/a.png', { key: 'attachments/a.png' }],
		['avatars/u1.webp', { customMetadata: { uploader: '1' } }]
	]);
	const env = {
		FILES: {
			async head(key) {
				return objects.get(key) || null;
			}
		}
	};

	assert.deepEqual(await validateMessageAttachment(env, { key: 'attachments/a.png' }), {
		ok: true,
		key: 'attachments/a.png'
	});
	const missing = await validateMessageAttachment(env, { key: 'attachments/missing.png' });
	assert.equal(missing.ok, false);
	assert.equal(missing.code, 'NOT_FOUND');

	assert.deepEqual(await validateAvatarKey(env, '', 1), { ok: true, key: null });
	assert.equal((await validateAvatarKey(env, 'avatars/u1.webp', 1)).ok, true);
	const stolen = await validateAvatarKey(env, 'avatars/u1.webp', 2);
	assert.equal(stolen.ok, false);
	assert.equal(stolen.status, 403);
});

test('scheduleR2Delete never deletes keys still referenced by live rows', async () => {
	const referencedKeys = new Set(['attachments/shared.png']);
	const pending = new Map();
	const deletedFromR2 = [];

	const db = {
		prepare(sql) {
			const makeStmt = (args) => ({
				async all() {
					if (sql.includes('FROM messages')) {
						return { results: referencedKeys.has(args[0]) ? [{ hit: 1 }] : [] };
					}
					if (sql.includes('SELECT object_key')) {
						return {
							results: [...pending.keys()]
								.slice(0, Number(args[0]) || 100)
								.map((object_key) => ({ object_key }))
						};
					}
					if (sql.includes('COUNT(*) AS total')) {
						return { results: [{ total: pending.size }] };
					}
					return { results: [] };
				},
				async run() {
					if (sql.includes('INSERT OR IGNORE INTO pending_r2_delete')) {
						pending.set(args[0], args[0]);
					} else if (sql.includes('DELETE FROM pending_r2_delete')) {
						pending.delete(args[0]);
					}
					return { meta: { changes: 1 } };
				}
			});
			return {
				bind(...args) {
					return makeStmt(args);
				},
				...makeStmt([])
			};
		},
		async batch(statements) {
			for (const stmt of statements) {
				await stmt.run();
			}
			return [];
		}
	};

	const env = {
		DB: db,
		FILES: {
			async delete(key) {
				deletedFromR2.push(key);
			}
		}
	};

	assert.equal(await isKeyReferenced(db, 'attachments/shared.png'), true);
	assert.equal(await isKeyReferenced(db, 'attachments/orphan.png'), false);

	const result = await scheduleR2Delete(env, [
		'attachments/shared.png',
		'attachments/orphan.png',
		'attachments/orphan.png',
		'../invalid.png'
	]);

	assert.equal(result.skipped, 1);
	assert.equal(result.deleted, 1);
	assert.deepEqual(deletedFromR2, ['attachments/orphan.png']);
	assert.equal(pending.size, 0);
});
