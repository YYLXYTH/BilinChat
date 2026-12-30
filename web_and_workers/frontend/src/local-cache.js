// Local persistence for messages (IndexedDB), sync metadata (IndexedDB) and
// media responses (Cache API). Every export is failure-tolerant so private
// browsing, SSR or non-secure contexts simply behave as "no local cache".

const DB_NAME = "bilinchat-local";
const DB_VERSION = 1;
const MESSAGES_STORE = "messages";
const META_STORE = "meta";
const MAX_STORED_MESSAGES = 400;

export const MEDIA_CACHE_NAME = "bilinchat-media-v1";
export const MEDIA_CACHE_HEADER = "x-bilinchat-cached-at";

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

function mediaUrlVariants(url) {
	const normalized = normalizeMediaUrl(url);
	if (!normalized) {
		return [];
	}
	const variants = [normalized];
	try {
		const parsed = new URL(normalized);
		parsed.searchParams.set("download", "1");
		if (parsed.href !== normalized) {
			variants.push(parsed.href);
		}
	} catch {
		// keep the plain normalized url only
	}
	return variants;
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

export async function deleteCachedMediaUrls(urls) {
	try {
		const list = Array.isArray(urls) ? urls : [urls];
		const targets = new Set();
		for (const url of list) {
			for (const variant of mediaUrlVariants(url)) {
				targets.add(variant);
			}
		}
		if (!targets.size) {
			return 0;
		}
		const cache = await openMediaCache();
		if (!cache) {
			return 0;
		}
		let deleted = 0;
		for (const target of targets) {
			try {
				if (await cache.delete(target)) {
					deleted += 1;
				}
			} catch {
				// keep deleting the rest
			}
		}
		return deleted;
	} catch {
		return 0;
	}
}

export async function clearMediaCache() {
	if (!canUseCacheStorage()) {
		return false;
	}
	try {
		return await caches.delete(MEDIA_CACHE_NAME);
	} catch {
		return false;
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
	try {
		const cache = await openMediaCache();
		if (!cache) {
			return { count: 0, bytes: 0 };
		}
		const requests = await cache.keys();
		let count = 0;
		let bytes = 0;
		for (const request of requests) {
			try {
				const response = await cache.match(request);
				if (!response) {
					continue;
				}
				count += 1;
				bytes += await responseBytes(response);
			} catch {
				// skip unreadable entries
			}
		}
		return { count, bytes };
	} catch {
		return { count: 0, bytes: 0 };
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
					cachedAt: Number.isFinite(cachedAt) ? cachedAt : 0,
					bytes: await responseBytes(response),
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

export async function deleteCachedMediaBefore(cutoffMs) {
	try {
		const limit = Number(cutoffMs);
		if (!Number.isFinite(limit) || limit <= 0) {
			return 0;
		}
		const cache = await openMediaCache();
		if (!cache) {
			return 0;
		}
		const requests = await cache.keys();
		let deleted = 0;
		for (const request of requests) {
			try {
				const response = await cache.match(request);
				const cachedAt = Number(
					response?.headers?.get(MEDIA_CACHE_HEADER) || 0,
				);
				if (Number.isFinite(cachedAt) && cachedAt > 0 && cachedAt < limit) {
					if (await cache.delete(request)) {
						deleted += 1;
					}
				}
			} catch {
				// keep deleting the rest
			}
		}
		return deleted;
	} catch {
		return 0;
	}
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
