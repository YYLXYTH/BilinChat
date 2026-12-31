import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { resolveFileCacheControl } from '../worker/src/api/upload.js';

function loadServiceWorker() {
	const listeners = {};
	const sandbox = {
		self: {
			location: { origin: 'https://chat.test' },
			addEventListener: (name, handler) => {
				listeners[name] = handler;
			},
			skipWaiting: () => {},
			clients: {
				claim: () => Promise.resolve(),
				matchAll: () => Promise.resolve([])
			}
		},
		caches: undefined,
		console,
		URL,
		Headers,
		Request,
		Response,
		Blob,
		setTimeout,
		clearTimeout
	};
	sandbox.globalThis = sandbox;
	vm.createContext(sandbox);
	const source = readFileSync(
		fileURLToPath(new URL('../frontend/public/sw.js', import.meta.url)),
		'utf8'
	);
	vm.runInContext(source, sandbox, { filename: 'sw.js' });
	return sandbox;
}

test('worker file Cache-Control follows avatars / auto media / download policy', () => {
	assert.equal(
		resolveFileCacheControl({ isAvatar: true, contentType: 'image/png' }),
		'public, max-age=31536000, immutable'
	);
	assert.equal(
		resolveFileCacheControl({
			isAvatar: false,
			contentType: 'image/webp'
		}),
		'private, max-age=31536000, immutable'
	);
	assert.equal(
		resolveFileCacheControl({
			isAvatar: false,
			contentType: 'audio/mpeg'
		}),
		'private, max-age=31536000, immutable'
	);
	assert.equal(
		resolveFileCacheControl({ isAvatar: false, contentType: 'video/mp4' }),
		'no-store'
	);
	assert.equal(
		resolveFileCacheControl({
			isAvatar: false,
			contentType: 'application/pdf'
		}),
		'no-store'
	);
	assert.equal(
		resolveFileCacheControl({
			isAvatar: true,
			contentType: 'image/png',
			download: true
		}),
		'no-store'
	);
	assert.equal(
		resolveFileCacheControl({
			isAvatar: false,
			contentType: 'audio/mpeg',
			download: true
		}),
		'no-store'
	);
});

test('service worker classifies auto-cacheable media and parses ranges', () => {
	const sw = loadServiceWorker();
	assert.equal(sw.isAutoCacheableType('image/png; charset=binary'), true);
	assert.equal(sw.isAutoCacheableType('audio/ogg'), true);
	assert.equal(sw.isAutoCacheableType('video/mp4'), false);
	assert.equal(sw.isAutoCacheableType('application/pdf'), false);

	assert.deepEqual(
		JSON.parse(JSON.stringify(sw.parseRangeHeader('bytes=2-5', 10))),
		{ type: 'range', start: 2, end: 5, length: 4 }
	);
	assert.deepEqual(
		JSON.parse(JSON.stringify(sw.parseRangeHeader('bytes=6-', 10))),
		{ type: 'range', start: 6, end: 9, length: 4 }
	);
	assert.deepEqual(
		JSON.parse(JSON.stringify(sw.parseRangeHeader('bytes=-3', 10))),
		{ type: 'range', start: 7, end: 9, length: 3 }
	);
	assert.deepEqual(
		JSON.parse(JSON.stringify(sw.parseRangeHeader('bytes=0-1,4-5', 10))),
		{ type: 'multi' }
	);
	assert.deepEqual(
		JSON.parse(JSON.stringify(sw.parseRangeHeader('bytes=20-30', 10))),
		{ type: 'invalid' }
	);
});

test('service worker synthesizes single-range 206 from cached body and rejects invalid ranges', async () => {
	const sw = loadServiceWorker();
	const full = new Response(new Uint8Array([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]), {
		status: 200,
		headers: { 'Content-Type': 'audio/mpeg', 'Content-Length': '10' }
	});
	const buffer = await full.arrayBuffer();
	const headers = new Headers(full.headers);
	const single = sw.buildRangeResponse(buffer, headers, 'bytes=2-5');
	assert.equal(single.status, 206);
	assert.equal(single.headers.get('Content-Range'), 'bytes 2-5/10');
	assert.equal(single.headers.get('Content-Length'), '4');
	assert.deepEqual([...new Uint8Array(await single.arrayBuffer())], [2, 3, 4, 5]);

	const suffix = sw.buildRangeResponse(buffer, headers, 'bytes=-2');
	assert.equal(suffix.status, 206);
	assert.equal(suffix.headers.get('Content-Range'), 'bytes 8-9/10');
	assert.deepEqual([...new Uint8Array(await suffix.arrayBuffer())], [8, 9]);

	const multi = sw.buildRangeResponse(buffer, headers, 'bytes=0-1,4-5');
	assert.equal(multi, null);

	const invalid = sw.buildRangeResponse(buffer, headers, 'bytes=20-30');
	assert.equal(invalid.status, 416);
	assert.equal(invalid.headers.get('Content-Range'), 'bytes */10');
});
