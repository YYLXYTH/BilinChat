// Local persistence for messages (IndexedDB), sync metadata (IndexedDB) and
// media responses (Cache API). Every export is failure-tolerant so private
// browsing, SSR or non-secure contexts simply behave as "no local cache".

const DB_NAME = "bilinchat-local";
const DB_VERSION = 2;
const MESSAGES_STORE = "messages";
const META_STORE = "meta";
const MEDIA_META_STORE = "mediaMeta";
const MAX_STORED_MESSAGES = 400;
const AUTO_MEDIA_CACHE_BUDGET_BYTES = 100 * 1024 * 1024;

export const MEDIA_CACHE_NAME = "bilinchat-media-v2";
export const MEDIA_CACHE_HEADER = "x-bilinchat-cached-at";
export const MEDIA_CACHE_KIND_HEADER = "x-bilinchat-cache-kind";
export const MEDIA_CACHE_KIND_AUTO = "auto";
export const MEDIA_CACHE_KIND_MANUAL = "manual";

let dbPromise = null;

function toUserId(userId) {
	const numeric = Number(userId || 0);
	return Number.isFinite(numeric) && numeric > 0 ? numeric : 0;
}

function roomStorageKey(userId, roomKey) {
	return `${userId}:${roomKey}`;
}

function metaStorageKey(userId) {
	return `${userId}`;
}

function canUseIndexedDb() {
	return typeof indexedDB !== "undefined";
}

function openDb() {
	if (!canUseIndexedDb()) {
		return Promise.resolve(null);
	}
	if (dbPromise) {
		return dbPromise;
	}
	dbPromise = new Promise((resolve) => {
		let request;
		try {
			request = indexedDB.open(DB_NAME, DB_VERSION);
		} catch {
			resolve(null);
			return;
		}
		request.onupgradeneeded = () => {
			try {
				const db = request.result;
				if (!db.objectStoreNames.contains(MESSAGES_STORE)) {
					const store = db.createObjectStore(MESSAGES_STORE, {
						keyPath: "key",
					});
					store.createIndex("userId", "userId", { unique: false });
				}
				if (!db.objectStoreNames.contains(META_STORE)) {
					db.createObjectStore(META_STORE, { keyPath: "key" });
				}
				if (!db.objectStoreNames.contains(MEDIA_META_STORE)) {
					const mediaStore = db.createObjectStore(MEDIA_META_STORE, {
						keyPath: "url",
					});
					mediaStore.createIndex("kind", "kind", { unique: false });
					mediaStore.createIndex("cachedAt", "cachedAt", { unique: false });
				}
			} catch {
				// ignore schema errors; the open request will fail or be unusable
			}
		};
		request.onsuccess = () => {
			const db = request.result;
			try {
				db.onversionchange = () => {
					db.close();
					dbPromise = null;
				};
			} catch {
				// ignore
			}
			resolve(db);
		};
		request.onerror = () => resolve(null);
		request.onblocked = () => resolve(null);
	}).then((db) => {
		if (!db) {
			dbPromise = null;
		}
		return db;
	});
	return dbPromise;
}

function requestToPromise(request) {
	return new Promise((resolve, reject) => {
		request.onsuccess = () => resolve(request.result);
		request.onerror = () =>
			reject(request.error || new Error("IndexedDB request failed"));
	});
}

async function withTransaction(storeNames, mode, work) {
	const db = await openDb();
	if (!db) {
		return null;
	}
	return new Promise((resolve) => {
		let tx;
		try {
			tx = db.transaction(storeNames, mode);
		} catch {
			resolve(null);
			return;
		}
		let result;
		let failed = false;
		tx.oncomplete = () => resolve(failed ? null : result);
		tx.onerror = () => {
			failed = true;
		};
		tx.onabort = () => {
			failed = true;
			resolve(null);
		};
		Promise.resolve()
			.then(() => work(tx))
			.then((value) => {
				result = value;
			})
			.catch(() => {
				failed = true;
				try {
					tx.abort();
				} catch {
					// transaction already finished
				}
				resolve(null);
			});
	});
}

async function getUserRoomRecords(store, userId) {
	const index = store.index("userId");
	const records = await requestToPromise(index.getAll(userId));
	return Array.isArray(records) ? records : [];
}

function cloneForStorage(value) {
	try {
		return JSON.parse(JSON.stringify(value));
	} catch {
		return null;
	}
}

/* ------------------------------------------------------------------
   Room messages
   ------------------------------------------------------------------ */

export async function loadRoomMessages(userId, roomKey) {
	try {
		const uid = toUserId(userId);
		if (!uid || !roomKey) {
			return null;
		}
		const record = await withTransaction(
			[MESSAGES_STORE],
			"readonly",
			(tx) =>
				requestToPromise(
					tx.objectStore(MESSAGES_STORE).get(roomStorageKey(uid, roomKey)),
				),
		);
		if (!record || Number(record.userId) !== uid) {
			return null;
		}
		if (String(record.roomKey || "") !== String(roomKey)) {
			return null;
		}
		if (!Array.isArray(record.messages)) {
			return null;
		}
		return record;
	} catch {
		return null;
	}
}

export async function saveRoomMessages(userId, roomKey, payload = {}) {
	try {
		const uid = toUserId(userId);
		if (!uid || !roomKey) {
			return false;
		}
		const source = Array.isArray(payload?.messages)
			? payload.messages.filter(Boolean)
			: [];
		const overflow = source.length > MAX_STORED_MESSAGES;
		const sliced = overflow ? source.slice(-MAX_STORED_MESSAGES) : source;
		const messages = [];
		for (const item of sliced) {
			const copy = cloneForStorage(item);
			if (copy) {
				messages.push(copy);
			}
		}
		const record = {
			key: roomStorageKey(uid, roomKey),
			userId: uid,
			roomKey: String(roomKey),
			messages,
			// Dropping the oldest messages from the cache means older history
			// can still be fetched from the server.
			hasMoreOlder: Boolean(payload?.hasMoreOlder) || overflow,
			updatedAt: Date.now(),
		};
		const result = await withTransaction(
			[MESSAGES_STORE],
			"readwrite",
			async (tx) => {
				tx.objectStore(MESSAGES_STORE).put(record);
				return true;
			},
		);
		return result === true;
	} catch {
		return false;
	}
}

export async function deleteRoomMessages(userId, roomKey) {
	try {
		const uid = toUserId(userId);
		if (!uid || !roomKey) {
			return false;
		}
		const result = await withTransaction(
			[MESSAGES_STORE],
			"readwrite",
			async (tx) => {
				tx.objectStore(MESSAGES_STORE).delete(roomStorageKey(uid, roomKey));
				return true;
			},
		);
		return result === true;
	} catch {
		return false;
	}
}

export async function listCachedRooms(userId) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return [];
		}
		const result = await withTransaction(
			[MESSAGES_STORE],
			"readonly",
			async (tx) => {
				const records = await getUserRoomRecords(
					tx.objectStore(MESSAGES_STORE),
					uid,
				);
				const rooms = [];
				for (const record of records) {
					const roomKey = String(record?.roomKey || "");
					if (!roomKey) {
						continue;
					}
					const list = Array.isArray(record?.messages) ? record.messages : [];
					let latestAt = 0;
					for (const message of list) {
						const parsed = Date.parse(message?.createdAt || "");
						if (Number.isFinite(parsed) && parsed > latestAt) {
							latestAt = parsed;
						}
					}
					rooms.push({ roomKey, count: list.length, latestAt });
				}
				return rooms;
			},
		);
		if (!Array.isArray(result)) {
			return [];
		}
		return result.sort(
			(left, right) =>
				right.latestAt - left.latestAt ||
				left.roomKey.localeCompare(right.roomKey),
		);
	} catch {
		return [];
	}
}

async function removeMessagesWhere(userId, options = {}) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return [];
		}
		const roomKeys = options?.roomKeys
			? new Set(Array.from(options.roomKeys).map((key) => String(key)))
			: null;
		const predicate =
			typeof options?.predicate === "function" ? options.predicate : null;
		if (!predicate) {
			return [];
		}
		const removed = [];
		await withTransaction([MESSAGES_STORE], "readwrite", async (tx) => {
			const store = tx.objectStore(MESSAGES_STORE);
			const records = await getUserRoomRecords(store, uid);
			for (const record of records) {
				const roomKey = String(record?.roomKey || "");
				if (roomKeys && !roomKeys.has(roomKey)) {
					continue;
				}
				const list = Array.isArray(record?.messages) ? record.messages : [];
				const kept = [];
				let changed = false;
				for (const message of list) {
					if (predicate(message)) {
						removed.push(message);
						changed = true;
					} else {
						kept.push(message);
					}
				}
				if (!changed) {
					continue;
				}
				if (kept.length) {
					store.put({
						...record,
						messages: kept,
						updatedAt: Date.now(),
					});
				} else {
					store.delete(record.key || roomStorageKey(uid, roomKey));
				}
			}
			return true;
		});
		return removed;
	} catch {
		return [];
	}
}

export async function removeMessageIdsFromCache(userId, ids) {
	try {
		const list = Array.isArray(ids) ? ids : [ids];
		const idSet = new Set(
			list.map((id) => Number(id)).filter((id) => Number.isFinite(id)),
		);
		if (!idSet.size) {
			return [];
		}
		return await removeMessagesWhere(userId, {
			predicate: (message) =>
				typeof message?.id === "number" && idSet.has(message.id),
		});
	} catch {
		return [];
	}
}

export async function removeMessagesUpToId(userId, roomKey, maxId) {
	try {
		const limit = Number(maxId);
		if (!roomKey || !Number.isFinite(limit) || limit <= 0) {
			return [];
		}
		return await removeMessagesWhere(userId, {
			roomKeys: [roomKey],
			predicate: (message) =>
				typeof message?.id === "number" && message.id <= limit,
		});
	} catch {
		return [];
	}
}

export async function pruneMessagesBefore(userId, cutoffIso, options = {}) {
	try {
		const cutoffMs = Date.parse(cutoffIso || "");
		if (!Number.isFinite(cutoffMs)) {
			return [];
		}
		return await removeMessagesWhere(userId, {
			roomKeys: options?.roomKeys,
			predicate: (message) => {
				const created = Date.parse(message?.createdAt || "");
				return Number.isFinite(created) && created < cutoffMs;
			},
		});
	} catch {
		return [];
	}
}

export async function clearMessages(userId, options = {}) {
	try {
		const beforeIso = options?.beforeIso;
		if (beforeIso) {
			return await pruneMessagesBefore(userId, beforeIso, {
				roomKeys: options?.roomKeys,
			});
		}
		return await removeMessagesWhere(userId, {
			roomKeys: options?.roomKeys,
			predicate: () => true,
		});
	} catch {
		return [];
	}
}

export async function countAllMessages(userId) {
	try {
		const rooms = await listCachedRooms(userId);
		return rooms.reduce((sum, item) => sum + Number(item.count || 0), 0);
	} catch {
		return 0;
	}
}

/* ------------------------------------------------------------------
   Sync metadata
   ------------------------------------------------------------------ */

export async function getSyncMeta(userId) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return null;
		}
		const record = await withTransaction([META_STORE], "readonly", (tx) =>
			requestToPromise(tx.objectStore(META_STORE).get(metaStorageKey(uid))),
		);
		return record && Number(record.userId) === uid ? record : null;
	} catch {
		return null;
	}
}

export async function setSyncMeta(userId, patch = {}) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return false;
		}
		const result = await withTransaction([META_STORE], "readwrite", async (tx) => {
			const store = tx.objectStore(META_STORE);
			const key = metaStorageKey(uid);
			const current = (await requestToPromise(store.get(key))) || {};
			const existingCursor = Number(current.syncCursor || 0);
			const safeExistingCursor =
				Number.isFinite(existingCursor) && existingCursor > 0
					? existingCursor
					: 0;
			let nextCursor = safeExistingCursor;
			if (patch?.syncCursor !== undefined) {
				const incomingCursor = Number(patch.syncCursor);
				const safeIncomingCursor =
					Number.isFinite(incomingCursor) && incomingCursor > 0
						? incomingCursor
						: 0;
				nextCursor = Math.max(safeExistingCursor, safeIncomingCursor);
			}
			const existingSince = String(current.syncSinceTime || "");
			let nextSince = existingSince;
			if (patch?.syncSinceTime !== undefined) {
				const incomingSince = String(patch.syncSinceTime || "");
				if (incomingSince) {
					const existingMs = Date.parse(existingSince);
					const incomingMs = Date.parse(incomingSince);
					if (!existingSince) {
						nextSince = incomingSince;
					} else if (Number.isFinite(existingMs) && Number.isFinite(incomingMs)) {
						nextSince = incomingMs > existingMs ? incomingSince : existingSince;
					} else if (Number.isFinite(incomingMs)) {
						nextSince = incomingSince;
					}
				}
			}
			const next = {
				key,
				userId: uid,
				syncCursor: nextCursor,
				syncSinceTime: nextSince,
				updatedAt: Date.now(),
			};
			store.put(next);
			return true;
		});
		return result === true;
	} catch {
		return false;
	}
}

export async function clearSyncMeta(userId) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return false;
		}
		const result = await withTransaction([META_STORE], "readwrite", async (tx) => {
			tx.objectStore(META_STORE).delete(metaStorageKey(uid));
			return true;
		});
		return result === true;
	} catch {
		return false;
	}
}

export async function clearAllLocalData(userId) {
	try {
		const uid = toUserId(userId);
		if (!uid) {
			return { messages: 0, rooms: 0 };
		}
		const result = await withTransaction(
			[MESSAGES_STORE, META_STORE],
			"readwrite",
			async (tx) => {
				const store = tx.objectStore(MESSAGES_STORE);
				const records = await getUserRoomRecords(store, uid);
				let messages = 0;
				for (const record of records) {
					messages += Array.isArray(record?.messages)
						? record.messages.length
						: 0;
					store.delete(
						record.key || roomStorageKey(uid, String(record?.roomKey || "")),
					);
				}
				tx.objectStore(META_STORE).delete(metaStorageKey(uid));
				return { messages, rooms: records.length };
			},
		);
		return result || { messages: 0, rooms: 0 };
	} catch {
		return { messages: 0, rooms: 0 };
	}
}

export async function clearLocalDataForUser(userId) {
	const uid = Number(userId || 0);
	if (Number.isFinite(uid) && uid > 0) {
		try {
			await clearAllLocalData(uid);
		} catch {
			// ignore local database failures
		}
	}
	try {
		await clearMediaCache();
	} catch {
		// ignore media cache failures
	}
	try {
		if (typeof localStorage !== "undefined") {
			localStorage.removeItem(`bilinchat.drafts.${userId}`);
			localStorage.removeItem(`bilinchat.recentSearches.${userId}`);
		}
	} catch {
		// ignore storage failures
	}
}

/* ------------------------------------------------------------------
   Media cache (Cache API, shared with /sw.js)
   ------------------------------------------------------------------ */

function canUseCacheStorage() {
	return typeof caches !== "undefined" && typeof location !== "undefined";
}

export function normalizeMediaUrl(url) {
	try {
		const raw = String(url || "").trim();
		if (!raw || typeof location === "undefined") {
			return "";
		}
		return new URL(raw, location.origin).href;
	} catch {
		return "";
	}
}

function normalizeMediaKind(kind) {
	return kind === MEDIA_CACHE_KIND_AUTO || kind === MEDIA_CACHE_KIND_MANUAL
		? kind
		: "";
}

export function normalizeManualMediaUrl(url) {
	const normalized = normalizeMediaUrl(url);
	if (!normalized) {
		return "";
	}
	try {
		const parsed = new URL(normalized);
		if (parsed.searchParams.get("download") === "1") {
			parsed.searchParams.delete("download");
			return parsed.href;
		}
	} catch {
		// keep normalized url
	}
	return normalized;
}

function mediaUrlVariants(url) {
	const normalized = normalizeMediaUrl(url);
	if (!normalized) {
		return [];
	}
	const variants = new Set([normalized]);
	try {
		const parsed = new URL(normalized);
		if (parsed.searchParams.get("download") === "1") {
			parsed.searchParams.delete("download");
		} else {
			parsed.searchParams.set("download", "1");
		}
		if (parsed.href !== normalized) {
			variants.add(parsed.href);
		}
	} catch {
		// keep the plain normalized url only
	}
	return [...variants];
}

function mediaResponseKind(response, url) {
	const header = String(
		response?.headers?.get(MEDIA_CACHE_KIND_HEADER) || "",
	)
		.trim()
		.toLowerCase();
	if (
		header === MEDIA_CACHE_KIND_AUTO ||
		header === MEDIA_CACHE_KIND_MANUAL
	) {
		return header;
	}
	try {
		const parsed = new URL(String(url || response?.url || ""));
		if (parsed.searchParams.get("download") === "1") {
			return MEDIA_CACHE_KIND_MANUAL;
		}
	} catch {
		// fall through to content type sniffing
	}
	const type = String(response?.headers?.get("content-type") || "")
		.split(";")[0]
		.trim()
		.toLowerCase();
	return type.startsWith("image/") || type.startsWith("audio/")
		? MEDIA_CACHE_KIND_AUTO
		: MEDIA_CACHE_KIND_MANUAL;
}

async function openMediaCache() {
	if (!canUseCacheStorage()) {
		return null;
	}
	try {
		return await caches.open(MEDIA_CACHE_NAME);
	} catch {
		return null;
	}
}

async function getMediaMeta(url) {
	try {
		const normalized = normalizeMediaUrl(url);
		if (!normalized) {
			return null;
		}
		const record = await withTransaction(
			[MEDIA_META_STORE],
			"readonly",
			(tx) =>
				requestToPromise(tx.objectStore(MEDIA_META_STORE).get(normalized)),
		);
		return record || null;
	} catch {
		return null;
	}
}

async function putMediaMeta(record) {
	try {
		if (!record?.url) {
			return false;
		}
		const result = await withTransaction(
			[MEDIA_META_STORE],
			"readwrite",
			async (tx) => {
				tx.objectStore(MEDIA_META_STORE).put(record);
				return true;
			},
		);
		return result === true;
	} catch {
		return false;
	}
}

async function deleteMediaMetaKeys(keys, kind = "") {
	try {
		if (!canUseIndexedDb()) {
			return false;
		}
		const targetKind = normalizeMediaKind(kind);
		const targets = new Set();
		for (const key of keys || []) {
			const value = String(key || "").trim();
			if (value) {
				targets.add(value);
			}
		}
		if (!targets.size) {
			return true;
		}
		const result = await withTransaction(
			[MEDIA_META_STORE],
			"readwrite",
			async (tx) => {
				const store = tx.objectStore(MEDIA_META_STORE);
				for (const target of targets) {
					if (!targetKind) {
						store.delete(target);
						continue;
					}
					const record = await requestToPromise(store.get(target));
					if (record?.kind === targetKind) {
						store.delete(target);
					}
				}
				return true;
			},
		);
		return result === true;
	} catch {
		return false;
	}
}

async function deleteMediaMetaUrls(urls, kind = "") {
	const targets = new Set();
	for (const url of urls || []) {
		for (const variant of mediaUrlVariants(url)) {
			targets.add(variant);
		}
	}
	return deleteMediaMetaKeys([...targets], kind);
}

async function clearMediaMetadata(kind = "") {
	try {
		if (!canUseIndexedDb()) {
			return false;
		}
		const targetKind = normalizeMediaKind(kind);
		const result = await withTransaction(
			[MEDIA_META_STORE],
			"readwrite",
			async (tx) => {
				const store = tx.objectStore(MEDIA_META_STORE);
				if (!targetKind) {
					store.clear();
					return true;
				}
				const records = await requestToPromise(store.getAll());
				for (const record of Array.isArray(records) ? records : []) {
					if (record?.kind === targetKind) {
						store.delete(record.url);
					}
				}
				return true;
			},
		);
		return result === true;
	} catch {
		return false;
	}
}

async function getAllMediaMeta() {
	try {
		const records = await withTransaction(
			[MEDIA_META_STORE],
			"readonly",
			(tx) => requestToPromise(tx.objectStore(MEDIA_META_STORE).getAll()),
		);
		return Array.isArray(records) ? records : [];
	} catch {
		return [];
	}
}

/**
 * Persist an explicitly downloaded media file as a manual Cache API entry
 * (never auto-evicted). Accepts a Response, Blob, ArrayBuffer or typed array.
 */
export async function saveManualMedia(url, input, options = {}) {
	try {
		const targetUrl =
			normalizeManualMediaUrl(url) || normalizeMediaUrl(url);
		if (!targetUrl || !input) {
			return null;
		}
		let blob = null;
		let contentType = String(options?.contentType || "").trim();
		if (typeof Blob !== "undefined" && input instanceof Blob) {
			blob = input;
			if (!contentType) {
				contentType = input.type || "";
			}
		} else if (
			typeof input === "object" &&
			typeof input.blob === "function"
		) {
			if (!contentType) {
				contentType = input.headers?.get("content-type") || "";
			}
			blob = await input.clone().blob();
		} else if (
			typeof ArrayBuffer !== "undefined" &&
			input instanceof ArrayBuffer
		) {
			blob = new Blob([input], { type: contentType });
		} else if (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView(input)) {
			blob = new Blob([input], { type: contentType });
		}
		if (!blob) {
			return null;
		}
		if (!contentType) {
			contentType = blob.type || "application/octet-stream";
		}
		const cache = await openMediaCache();
		if (!cache) {
			return null;
		}
		const now = Date.now();
		const variants = mediaUrlVariants(targetUrl);
		for (const variant of variants) {
			if (variant === targetUrl) {
				continue;
			}
			try {
				await cache.delete(variant);
			} catch {
				// keep writing the canonical entry
			}
		}
		const headers = new Headers();
		headers.set("Content-Type", contentType);
		headers.set("Content-Length", String(Number(blob.size || 0)));
		headers.set(MEDIA_CACHE_HEADER, String(now));
		headers.set(MEDIA_CACHE_KIND_HEADER, MEDIA_CACHE_KIND_MANUAL);
		const response = new Response(blob, {
			status: 200,
			statusText: "OK",
			headers,
		});
		await cache.put(new Request(targetUrl), response);
		const meta = {
			url: targetUrl,
			kind: MEDIA_CACHE_KIND_MANUAL,
			contentType,
			bytes: Number(blob.size || 0),
			cachedAt: now,
			lastAccessAt: now,
		};
		await putMediaMeta(meta);
		await deleteMediaMetaKeys(
			variants.filter((variant) => variant !== targetUrl),
		);
		return meta;
	} catch {
		return null;
	}
}

export async function getCachedMediaResponse(url) {
	try {
		const cache = await openMediaCache();
		if (!cache) {
			return null;
		}
		const ordered = [];
		const canonical = normalizeManualMediaUrl(url);
		if (canonical) {
			ordered.push(canonical);
		}
		for (const variant of mediaUrlVariants(url)) {
			if (!ordered.includes(variant)) {
				ordered.push(variant);
			}
		}
		for (const target of ordered) {
			try {
				const response = await cache.match(target);
				if (response) {
					return response;
				}
			} catch {
				// try next variant
			}
		}
		return null;
	} catch {
		return null;
	}
}

export async function getCachedMediaEntry(url) {
	try {
		const response = await getCachedMediaResponse(url);
		if (!response) {
			return null;
		}
		const normalized = normalizeMediaUrl(response.url || url) || String(url);
		const meta =
			(await getMediaMeta(normalized)) ||
			(await getMediaMeta(normalizeManualMediaUrl(normalized)));
		const bytes = await responseBytes(response);
		const cachedAtHeader = Number(
			response.headers?.get(MEDIA_CACHE_HEADER) || 0,
		);
		const cachedAt = Number.isFinite(meta?.cachedAt)
			? Number(meta.cachedAt)
			: Number.isFinite(cachedAtHeader) && cachedAtHeader > 0
				? cachedAtHeader
				: 0;
		const lastAccessAt = Number.isFinite(meta?.lastAccessAt)
			? Number(meta.lastAccessAt)
			: cachedAt;
		return {
			url: normalized,
			kind: meta?.kind || mediaResponseKind(response, normalized),
			contentType:
				response.headers?.get("content-type") || meta?.contentType || "",
			bytes,
			cachedAt,
			lastAccessAt,
		};
	} catch {
		return null;
	}
}

export async function getManualMediaEntry(url) {
	const entry = await getCachedMediaEntry(url);
	return entry?.kind === MEDIA_CACHE_KIND_MANUAL ? entry : null;
}

export async function isCachedMedia(url, kind = "") {
	const entry = await getCachedMediaEntry(url);
	if (!entry) {
		return false;
	}
	const targetKind = normalizeMediaKind(kind);
	return !targetKind || entry.kind === targetKind;
}

export async function updateMediaLastAccessAt(url, time = Date.now()) {
	try {
		const response = await getCachedMediaResponse(url);
		if (!response) {
			return false;
		}
		const normalized =
			normalizeManualMediaUrl(response.url || url) ||
			normalizeMediaUrl(url);
		if (!normalized) {
			return false;
		}
		const stampNumber = Number(time);
		const stamp =
			Number.isFinite(stampNumber) && stampNumber > 0
				? stampNumber
				: Date.now();
		const existing =
			(await getMediaMeta(normalized)) ||
			(await getMediaMeta(normalizeManualMediaUrl(normalized))) ||
			{};
		const cachedAtHeader = Number(
			response.headers?.get(MEDIA_CACHE_HEADER) || 0,
		);
		const cachedAt = Number.isFinite(existing.cachedAt)
			? Number(existing.cachedAt)
			: Number.isFinite(cachedAtHeader) && cachedAtHeader > 0
				? cachedAtHeader
				: stamp;
		const bytesHeader = Number(response.headers?.get("content-length") || 0);
		const bytes =
			Number.isFinite(existing.bytes) && existing.bytes > 0
				? Number(existing.bytes)
				: Number.isFinite(bytesHeader) && bytesHeader > 0
					? bytesHeader
					: await responseBytes(response);
		return await putMediaMeta({
			url: normalized,
			kind: existing.kind || mediaResponseKind(response, normalized),
			contentType:
				existing.contentType ||
				response.headers?.get("content-type") ||
				"",
			bytes,
			cachedAt,
			lastAccessAt: stamp,
		});
	} catch {
		return false;
	}
}

export async function deleteCachedMediaUrls(urls, kind = "") {
	try {
		const list = Array.isArray(urls) ? urls : [urls];
		const targetKind = normalizeMediaKind(kind);
		const targets = new Set();
		for (const url of list) {
			for (const variant of mediaUrlVariants(url)) {
				targets.add(variant);
			}
		}
		if (!targets.size) {
			return 0;
		}
		let deleted = 0;
		const cache = await openMediaCache();
		if (cache) {
			for (const target of targets) {
				try {
					if (targetKind) {
						const response = await cache.match(target);
						if (
							!response ||
							mediaResponseKind(response, target) !== targetKind
						) {
							continue;
						}
					}
					if (await cache.delete(target)) {
						deleted += 1;
					}
				} catch {
					// keep deleting the rest
				}
			}
		}
		await deleteMediaMetaUrls(
			list.map((url) => normalizeMediaUrl(url)).filter(Boolean),
			targetKind,
		);
		return deleted;
	} catch {
		return 0;
	}
}

export async function clearMediaCache(kind = "") {
	const targetKind = normalizeMediaKind(kind);
	try {
		if (!targetKind) {
			let deleted = false;
			if (canUseCacheStorage()) {
				try {
					deleted = await caches.delete(MEDIA_CACHE_NAME);
				} catch {
					deleted = false;
				}
			}
			await clearMediaMetadata("");
			return deleted;
		}
		let deletedCount = 0;
		const cache = await openMediaCache();
		if (cache) {
			const requests = await cache.keys();
			for (const request of requests) {
				try {
					const response = await cache.match(request);
					if (!response) {
						continue;
					}
					if (
						mediaResponseKind(response, request.url) !== targetKind
					) {
						continue;
					}
					if (await cache.delete(request)) {
						deletedCount += 1;
					}
				} catch {
					// keep deleting the rest
				}
			}
		}
		await clearMediaMetadata(targetKind);
		return deletedCount > 0;
	} catch {
		await clearMediaMetadata(targetKind);
		return false;
	}
}

export async function clearAutoMediaCache() {
	return clearMediaCache(MEDIA_CACHE_KIND_AUTO);
}

export async function clearManualMediaCache() {
	return clearMediaCache(MEDIA_CACHE_KIND_MANUAL);
}

export async function pruneAutoMediaCache(
	budgetBytes = AUTO_MEDIA_CACHE_BUDGET_BYTES,
) {
	try {
		const limit = Number(budgetBytes);
		if (!Number.isFinite(limit) || limit <= 0) {
			return 0;
		}
		const cache = await openMediaCache();
		if (!cache) {
			return 0;
		}
		const metaList = await getAllMediaMeta();
		const metaByUrl = new Map();
		for (const record of metaList) {
			if (record?.url) {
				metaByUrl.set(record.url, record);
			}
		}
		const requests = await cache.keys();
		const entries = [];
		let total = 0;
		for (const request of requests) {
			try {
				const response = await cache.match(request);
				if (!response) {
					continue;
				}
				if (
					mediaResponseKind(response, request.url) !==
					MEDIA_CACHE_KIND_AUTO
				) {
					continue;
				}
				const bytes = await responseBytes(response);
				const meta =
					metaByUrl.get(request.url) ||
					metaByUrl.get(normalizeManualMediaUrl(request.url));
				const cachedAt = Number(
					response.headers?.get(MEDIA_CACHE_HEADER) || 0,
				);
				const lastAccessAt =
					Number(meta?.lastAccessAt) ||
					(Number.isFinite(cachedAt) && cachedAt > 0
						? cachedAt
						: 0);
				total += bytes;
				entries.push({
					request,
					url: request.url,
					bytes,
					lastAccessAt,
				});
			} catch {
				// skip unreadable entries
			}
		}
		if (total <= limit) {
			return 0;
		}
		entries.sort(
			(left, right) =>
				left.lastAccessAt - right.lastAccessAt ||
				left.url.localeCompare(right.url),
		);
		let deleted = 0;
		for (const entry of entries) {
			if (total <= limit) {
				break;
			}
			try {
				if (await cache.delete(entry.request)) {
					deleted += 1;
					total -= entry.bytes;
					await deleteMediaMetaKeys([entry.url]);
				}
			} catch {
				// keep pruning the rest
			}
		}
		return deleted;
	} catch {
		return 0;
	}
}

async function responseBytes(response) {
	if (!response) {
		return 0;
	}
	try {
		const header = Number(response.headers?.get("content-length"));
		if (Number.isFinite(header) && header > 0) {
			return header;
		}
	} catch {
		// fall back to blob size
	}
	try {
		const blob = await response.clone().blob();
		return Number(blob?.size || 0);
	} catch {
		return 0;
	}
}

export async function getMediaCacheStats() {
	const empty = {
		count: 0,
		bytes: 0,
		autoCount: 0,
		autoBytes: 0,
		manualCount: 0,
		manualBytes: 0,
		auto: { count: 0, bytes: 0 },
		manual: { count: 0, bytes: 0 },
	};
	try {
		const cache = await openMediaCache();
		if (!cache) {
			return empty;
		}
		const requests = await cache.keys();
		const stats = {
			...empty,
			auto: { count: 0, bytes: 0 },
			manual: { count: 0, bytes: 0 },
		};
		for (const request of requests) {
			try {
				const response = await cache.match(request);
				if (!response) {
					continue;
				}
				const bytes = await responseBytes(response);
				const kind = mediaResponseKind(response, request.url);
				if (kind === MEDIA_CACHE_KIND_MANUAL) {
					stats.manual.count += 1;
					stats.manual.bytes += bytes;
				} else {
					stats.auto.count += 1;
					stats.auto.bytes += bytes;
				}
			} catch {
				// skip unreadable entries
			}
		}
		stats.autoCount = stats.auto.count;
		stats.autoBytes = stats.auto.bytes;
		stats.manualCount = stats.manual.count;
		stats.manualBytes = stats.manual.bytes;
		stats.count = stats.autoCount + stats.manualCount;
		stats.bytes = stats.autoBytes + stats.manualBytes;
		return stats;
	} catch {
		return empty;
	}
}

export async function getMediaCacheEntries() {
	try {
		const cache = await openMediaCache();
		if (!cache) {
			return [];
		}
		const requests = await cache.keys();
		const entries = [];
		for (const request of requests) {
			try {
				const response = await cache.match(request);
				if (!response) {
					continue;
				}
				const cachedAt = Number(
					response.headers?.get(MEDIA_CACHE_HEADER) || 0,
				);
				entries.push({
					url: request.url,
					kind: mediaResponseKind(response, request.url),
					cachedAt: Number.isFinite(cachedAt) ? cachedAt : 0,
					bytes: await responseBytes(response),
					contentType: response.headers?.get("content-type") || "",
				});
			} catch {
				// skip unreadable entries
			}
		}
		return entries;
	} catch {
		return [];
	}
}

export async function deleteCachedMediaBefore(cutoffMs, kind = "") {
	try {
		const limit = Number(cutoffMs);
		if (!Number.isFinite(limit) || limit <= 0) {
			return 0;
		}
		const targetKind = normalizeMediaKind(kind);
		const cache = await openMediaCache();
		let deleted = 0;
		if (cache) {
			const requests = await cache.keys();
			for (const request of requests) {
				try {
					const response = await cache.match(request);
					if (!response) {
						continue;
					}
					if (
						targetKind &&
						mediaResponseKind(response, request.url) !== targetKind
					) {
						continue;
					}
					const cachedAt = Number(
						response?.headers?.get(MEDIA_CACHE_HEADER) || 0,
					);
					if (
						Number.isFinite(cachedAt) &&
						cachedAt > 0 &&
						cachedAt < limit
					) {
						if (await cache.delete(request)) {
							deleted += 1;
						}
					}
				} catch {
					// keep deleting the rest
				}
			}
		}
		// Metadata cleanup by createdAt regardless of cache availability.
		try {
			if (canUseIndexedDb()) {
				await withTransaction(
					[MEDIA_META_STORE],
					"readwrite",
					async (tx) => {
						const store = tx.objectStore(MEDIA_META_STORE);
						const records = await requestToPromise(store.getAll());
						for (const record of Array.isArray(records) ? records : []) {
							if (
								targetKind &&
								record?.kind !== targetKind
							) {
								continue;
							}
							const cachedAt = Number(record?.cachedAt || 0);
							if (
								Number.isFinite(cachedAt) &&
								cachedAt > 0 &&
								cachedAt < limit
							) {
								store.delete(record.url);
							}
						}
						return true;
					},
				);
			}
		} catch {
			// ignore metadata cleanup failures
		}
		return deleted;
	} catch {
		return 0;
	}
}

export async function deleteCachedMediaByCreatedAt(cutoffMs, kind = "") {
	return deleteCachedMediaBefore(cutoffMs, kind);
}

export function collectAttachmentUrls(messages) {
	const list = Array.isArray(messages)
		? messages
		: messages
			? [messages]
			: [];
	const urls = new Set();
	const add = (value) => {
		const raw = String(value || "").trim();
		if (!raw) {
			return;
		}
		const normalized = normalizeMediaUrl(raw);
		urls.add(normalized || raw);
	};
	for (const message of list) {
		if (!message || typeof message !== "object") {
			continue;
		}
		const attachment =
			message.attachment && typeof message.attachment === "object"
				? message.attachment
				: null;
		const direct = attachment?.url || message.url || "";
		if (direct) {
			add(direct);
		}
		const key = String(attachment?.key || "").trim();
		if (key) {
			add(`/files/${encodeURIComponent(key)}`);
		}
	}
	return [...urls];
}
