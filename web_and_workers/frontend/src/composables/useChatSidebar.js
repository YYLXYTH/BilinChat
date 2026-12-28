import { computed, reactive, ref } from "vue";
import api from "../api.js";
import { getSyncMeta, setSyncMeta } from "../local-cache.js";

const SIDEBAR_REFRESH_DEBOUNCE_MS = 350;
const READ_FLUSH_DEBOUNCE_MS = 1000;
const MAX_SYNC_PAGES = 25;
const SYNC_PAGE_SIZE = 200;

export function useChatSidebar({
	error,
	applyActiveChannel,
	selectDm,
	getActiveRoomKey,
	getSessionUserId,
	isActiveRoomAtBottom,
	getActiveCallForRoom,
}) {
	const channels = ref([]);
	const dms = ref([]);
	const users = ref([]);
	const sidebarLoading = ref(false);
	const initialized = ref(false);
	const showQuickActions = ref(false);
	const quickActionMode = ref("");
	const groupSubmitting = ref(false);
	const createGroupForm = reactive({
		name: "",
		description: "",
		kind: "public",
		memberUserIds: [],
	});

	let bootstrapEtag = "";
	let refreshPromise = null;
	let refreshTimer = null;
	const syncCursor = ref(0);
	const syncSinceTime = ref("");
	let catchUpPromise = null;
	let syncMetaLoadedFor = 0;
	let syncMetaHydrating = null;
	let syncMetaRestored = false;

	function persistSyncMeta() {
		const userId = Number(getSessionUserId?.() || 0);
		if (!userId) {
			return;
		}
		void setSyncMeta(userId, {
			syncCursor: Number(syncCursor.value || 0),
			syncSinceTime: syncSinceTime.value || "",
		});
	}

	// Load the last synced cursor / server timestamp for the signed-in user so
	// a page reload resumes incremental sync (including tombstones) instead of
	// pulling from zero.
	async function hydrateSyncMeta() {
		const userId = Number(getSessionUserId?.() || 0);
		if (!userId) {
			return false;
		}
		if (syncMetaLoadedFor === userId) {
			return true;
		}
		if (syncMetaHydrating && syncMetaHydrating.userId === userId) {
			try {
				await syncMetaHydrating.promise;
			} catch {
				// ignore hydration failures
			}
			return syncMetaLoadedFor === userId;
		}
		const promise = (async () => {
			let meta = null;
			try {
				meta = await getSyncMeta(userId);
			} catch {
				meta = null;
			}
			if (Number(getSessionUserId?.() || 0) !== userId) {
				return;
			}
			syncMetaLoadedFor = userId;
			syncMetaRestored = false;
			if (!meta) {
				return;
			}
			const metaCursor = Number(meta.syncCursor || 0);
			if (Number.isFinite(metaCursor) && metaCursor > Number(syncCursor.value || 0)) {
				syncCursor.value = metaCursor;
			}
			const metaTime = String(meta.syncSinceTime || "");
			if (metaTime) {
				const currentTime = String(syncSinceTime.value || "");
				const metaMs = Date.parse(metaTime);
				const currentMs = Date.parse(currentTime);
				if (
					!currentTime ||
					(Number.isFinite(metaMs) &&
						(!Number.isFinite(currentMs) || metaMs > currentMs))
				) {
					syncSinceTime.value = metaTime;
				}
			}
			if (metaCursor > 0 || metaTime) {
				syncMetaRestored = true;
			}
		})();
		syncMetaHydrating = { userId, promise };
		try {
			await promise;
		} finally {
			if (syncMetaHydrating?.promise === promise) {
				syncMetaHydrating = null;
			}
		}
		return syncMetaLoadedFor === userId;
	}

	const lastSentRead = new Map();
	const pendingReads = new Map();
	let readTimer = null;
	let flushingReads = false;

	const groupVisibilityOptions = [
		{
			label: "公开群组",
			value: "public",
			description: "所有成员可见，可自行加入",
		},
		{
			label: "私有群组",
			value: "private",
			description: "仅受邀成员可见",
		},
	];

	function isOwnSender(senderId) {
		return (
			Number(senderId) > 0 &&
			Number(senderId) === Number(getSessionUserId?.() || 0)
		);
	}

	function userById(userId) {
		const numeric = Number(userId);
		return users.value.find((user) => Number(user.id) === numeric) || null;
	}

	const usersWithoutDm = computed(() => {
		const dmUserIds = new Set(
			dms.value.map((item) => Number(item.otherUser?.id)),
		);
		const selfId = Number(getSessionUserId?.() || 0);
		return users.value.filter(
			(user) => Number(user.id) !== selfId && !dmUserIds.has(Number(user.id)),
		);
	});

	function callPreviewText(call) {
		if (!call) return "";
		if (call.kind === "video") return "正在进行视频通话";
		if (call.kind === "screen") return "正在进行屏幕共享";
		return "正在进行语音通话";
	}

	function buildPreview(lastMessage, kind) {
		if (!lastMessage) {
			return "";
		}
		const content =
			String(lastMessage.content || "").trim() ||
			(lastMessage.attachment
				? `[文件] ${lastMessage.attachment.name || ""}`.trim()
				: "新消息");
		const senderName = lastMessage.sender?.displayName || "";
		if (isOwnSender(lastMessage.sender?.id)) {
			return `我: ${content}`;
		}
		if (kind === "dm" || !senderName) {
			return content;
		}
		return `${senderName}: ${content}`;
	}

	function timeValue(value) {
		if (!value) {
			return 0;
		}
		const parsed = new Date(value).getTime();
		return Number.isNaN(parsed) ? 0 : parsed;
	}

	const conversationItems = computed(() => {
		const dmItems = dms.value.map((dm) => {
			const settings = dm.mySettings || {};
			const remark = String(settings.remark || "");
			const baseTitle = dm.otherUser?.displayName || dm.name || "私信";
			return {
				key: `dm:${dm.id}`,
				id: dm.id,
				kind: "dm",
				title: remark || baseTitle,
				remark,
				originalTitle: baseTitle,
				subtitle: `@${dm.otherUser?.username || ""}`,
				preview: callPreviewText(getActiveCallForRoom?.("dm", Number(dm.id))) || buildPreview(dm.lastMessage, "dm"),
				avatarUrl: dm.otherUser?.avatarUrl || "",
				fallback: baseTitle.slice(0, 1) || "私",
				lastMessageAt: dm.lastMessageAt || "",
				lastMessageId: Number(dm.lastMessage?.id || 0),
				unreadCount: Number(dm.unreadCount || 0),
				mentionCount: Number(dm.mentionCount || 0),
				previewTag: Number(dm.mentionCount || 0) > 0 ? dm.previewTag || "[有人@我]" : "",
				isPinned: Boolean(settings.isPinned),
				notifyMode: settings.notifyMode || "all",
				source: dm,
			};
		});

		const channelItems = channels.value.map((channel) => {
			const settings = channel.mySettings || {};
			const remark = String(settings.remark || "");
			return {
				key: `${channel.kind}:${channel.id}`,
				id: channel.id,
				kind: channel.kind,
				title: remark || channel.name,
				remark,
				originalTitle: channel.name,
				subtitle:
					channel.kind === "public" && !channel.isMember
						? "公开群组 · 点击加入"
						: `群主 ${channel.ownerDisplayName || "未知"}`,
				preview: callPreviewText(getActiveCallForRoom?.(channel.kind, Number(channel.id))) || buildPreview(channel.lastMessage, channel.kind),
				avatarUrl: channel.avatarUrl || "",
				fallback: channel.name ? channel.name.slice(0, 1) : "群",
				lastMessageAt: channel.lastMessageAt || "",
				lastMessageId: Number(channel.lastMessage?.id || 0),
				unreadCount: Number(channel.unreadCount || 0),
				mentionCount: Number(channel.mentionCount || 0),
				previewTag: Number(channel.mentionCount || 0) > 0 ? channel.previewTag || "[有人@我]" : "",
				isPinned: Boolean(settings.isPinned),
				notifyMode: settings.notifyMode || "all",
				source: channel,
			};
		});

		return [...dmItems, ...channelItems].sort((left, right) => {
			if (left.isPinned !== right.isPinned) {
				return left.isPinned ? -1 : 1;
			}
			const leftTime = timeValue(left.lastMessageAt);
			const rightTime = timeValue(right.lastMessageAt);
			if (leftTime !== rightTime) {
				return rightTime - leftTime;
			}
			return left.title.localeCompare(right.title, "zh-CN");
		});
	});

	const unreadTotal = computed(() =>
		conversationItems.value.reduce(
			(sum, item) => sum + Number(item.unreadCount || 0),
			0,
		),
	);

	function formatListTime(value) {
		if (!value) {
			return "";
		}
		const date = new Date(value);
		if (Number.isNaN(date.getTime())) {
			return "";
		}
		const now = new Date();
		const startOfToday = new Date(
			now.getFullYear(),
			now.getMonth(),
			now.getDate(),
		);
		const startOfDate = new Date(
			date.getFullYear(),
			date.getMonth(),
			date.getDate(),
		);
		const dayDiff = Math.round((startOfToday - startOfDate) / 86400000);
		const pad = (number) => String(number).padStart(2, "0");
		if (dayDiff === 0) {
			return `${pad(date.getHours())}:${pad(date.getMinutes())}`;
		}
		if (dayDiff === 1) {
			return "昨天";
		}
		if (date.getFullYear() === now.getFullYear()) {
			return `${date.getMonth() + 1}/${date.getDate()}`;
		}
		return `${date.getFullYear()}/${date.getMonth() + 1}/${date.getDate()}`;
	}

	function resetQuickActions() {
		showQuickActions.value = false;
		quickActionMode.value = "";
		createGroupForm.name = "";
		createGroupForm.description = "";
		createGroupForm.kind = "public";
		createGroupForm.memberUserIds = [];
	}

	function toggleQuickActions() {
		showQuickActions.value = !showQuickActions.value;
		if (!showQuickActions.value) {
			quickActionMode.value = "";
		}
	}

	function setQuickActionMode(mode) {
		quickActionMode.value = String(mode || "");
	}

	function findRoom(kind, id) {
		const numericId = Number(id);
		if (kind === "dm") {
			return (
				dms.value.find((item) => Number(item.id) === numericId) || null
			);
		}
		return (
			channels.value.find((item) => Number(item.id) === numericId) || null
		);
	}

	function findRoomByChannelId(channelId) {
		const numericId = Number(channelId);
		return (
			channels.value.find((item) => Number(item.id) === numericId) ||
			dms.value.find((item) => Number(item.id) === numericId) ||
			null
		);
	}

	function hasRoom(room) {
		return Boolean(room && findRoom(room.kind, room.id));
	}

	function getRoom(kind, id) {
		return findRoom(kind, id);
	}

	function isActivelyViewing(roomKey) {
		if (!roomKey || getActiveRoomKey?.() !== roomKey) {
			return false;
		}
		if (typeof document === "undefined") {
			return false;
		}
		if (document.visibilityState !== "visible") {
			return false;
		}
		const focused =
			typeof document.hasFocus === "function" ? document.hasFocus() : true;
		if (!focused) {
			return false;
		}
		if (typeof isActiveRoomAtBottom === "function") {
			return Boolean(isActiveRoomAtBottom());
		}
		return true;
	}

	async function refreshSidebar(options = {}) {
		const silent = Boolean(options?.silent);
		const force = Boolean(options?.force);

		if (refreshPromise) {
			if (!force) {
				return refreshPromise;
			}
			while (refreshPromise) {
				try {
					await refreshPromise;
				} catch {
					// ignore and retry with a fresh request
				}
			}
		}

		if (!silent) {
			sidebarLoading.value = true;
		}

		const request = (async () => {
			try {
				const payload = await api.bootstrap(force ? "" : bootstrapEtag);
				if (payload?.notModified) {
					return { notModified: true };
				}
				const wasInitialized = initialized.value;
				channels.value = payload.channels || [];
				dms.value = payload.dms || [];
				users.value = payload.users || [];
				bootstrapEtag = payload.etag || "";
				initialized.value = true;

				if (!wasInitialized) {
					await hydrateSyncMeta();
					const latest = Number(payload.latestMessageId || 0);
					if (
						!syncMetaRestored &&
						latest > Number(syncCursor.value || 0)
					) {
						syncCursor.value = latest;
						persistSyncMeta();
					}
				}

				// Keep an open, actively viewed conversation free of an unread
				// badge even if the server snapshot was taken before our read
				// cursor was persisted.
				const activeKey = getActiveRoomKey?.() || "";
				if (activeKey && isActivelyViewing(activeKey)) {
					const active = findRoom(
						activeKey.slice(0, activeKey.indexOf(":")),
						activeKey.slice(activeKey.indexOf(":") + 1),
					);
					if (active) {
						active.unreadCount = 0;
					}
				}

				return payload;
			} finally {
				sidebarLoading.value = false;
			}
		})();

		refreshPromise = request;
		try {
			return await request;
		} finally {
			if (refreshPromise === request) {
				refreshPromise = null;
			}
		}
	}

	function scheduleSidebarRefresh() {
		if (refreshTimer) {
			return;
		}
		refreshTimer = setTimeout(() => {
			refreshTimer = null;
			refreshSidebar({ silent: true, force: true }).catch(() => {});
		}, SIDEBAR_REFRESH_DEBOUNCE_MS);
	}

	function applyMessageToSidebar(room, message, options = {}) {
		if (!room || !message) {
			return { known: false, applied: false };
		}
		const target = findRoom(room.kind, room.id);
		if (!target) {
			return { known: false, applied: false };
		}

		const own =
			typeof options.own === "boolean"
				? options.own
				: isOwnSender(message.sender?.id);
		const incomingId = Number(message.id || 0);
		const existingId = Number(target.lastMessage?.id || 0);
		let applied = false;

		if (incomingId > existingId) {
			const content =
				message.content ||
				(message.attachment
					? `[文件] ${message.attachment.name || ""}`.trim()
					: "");
			const mentionedIds = Array.isArray(message.mentionedUserIds)
				? message.mentionedUserIds.map(Number)
				: [];
			const selfId = Number(getSessionUserId?.() || 0);
			const mentionsMe =
				!own &&
				(Boolean(message.mentionAll) ||
					mentionedIds.includes(selfId) ||
					(content.includes("@全体成员") && room.kind !== "dm"));
			target.lastMessage = {
				id: incomingId,
				content,
				mentionAll: Boolean(message.mentionAll),
				mentionMe: mentionsMe,
				attachment: message.attachment
					? { name: message.attachment.name || "" }
					: null,
				createdAt: message.createdAt,
				sender: {
					id: message.sender?.id,
					displayName: message.sender?.displayName || "",
				},
			};
			target.lastMessageAt = message.createdAt || target.lastMessageAt;
			applied = true;

			if (options.incrementUnread !== false && !own) {
				const key = `${room.kind}:${room.id}`;
				if (isActivelyViewing(key)) {
					target.unreadCount = 0;
				} else {
					target.unreadCount = Number(target.unreadCount || 0) + 1;
				}
				if (mentionsMe) {
					target.mentionCount = Number(target.mentionCount || 0) + 1;
					target.previewTag = "[有人@我]";
				}
			}
		}

		return { known: true, applied };
	}

	function applyInboxMessage(payload) {
		const room = payload?.room;
		const message = payload?.message;
		if (!room || !message) {
			return { known: false, applied: false };
		}
		const result = applyMessageToSidebar(room, message, {
			own: typeof payload.own === "boolean" ? payload.own : undefined,
			incrementUnread: true,
		});
		if (!result.known) {
			scheduleSidebarRefresh();
		}
		return result;
	}

	function applyOwnMessage(room, message) {
		return applyMessageToSidebar(room, message, {
			own: true,
			incrementUnread: false,
		});
	}

	function removeRoom(kind, id) {
		const numericId = Number(id);
		if (kind === "dm") {
			const before = dms.value.length;
			dms.value = dms.value.filter((item) => Number(item.id) !== numericId);
			return dms.value.length !== before;
		}
		const before = channels.value.length;
		channels.value = channels.value.filter(
			(item) => Number(item.id) !== numericId,
		);
		return channels.value.length !== before;
	}

	function applySyncRooms(rooms) {
		if (!Array.isArray(rooms)) {
			return { changed: false, structural: false };
		}
		let changed = false;
		let structural = false;
		const seen = new Set();

		for (const room of rooms) {
			if (!room || typeof room.kind !== "string") {
				continue;
			}
			const id = Number(room.id);
			if (!Number.isFinite(id)) {
				continue;
			}
			const key = `${room.kind}:${id}`;
			seen.add(key);
			const target = findRoom(room.kind, id);
			if (!target) {
				changed = true;
				structural = true;
				continue;
			}

			if (room.kind === "dm") {
				const other = room.otherUser;
				if (other && typeof other === "object") {
					const nextOther = { ...(target.otherUser || {}), ...other };
					if (
						nextOther.displayName !== target.otherUser?.displayName ||
						nextOther.username !== target.otherUser?.username ||
						nextOther.avatarUrl !== target.otherUser?.avatarUrl
					) {
						target.otherUser = nextOther;
						changed = true;
					}
				}
				continue;
			}

			if (room.name && target.name !== room.name) {
				target.name = room.name;
				changed = true;
			}
			if (
				room.description !== undefined &&
				target.description !== room.description
			) {
				target.description = room.description;
				changed = true;
			}
			if (
				room.avatarUrl !== undefined &&
				(target.avatarUrl || "") !== (room.avatarUrl || "")
			) {
				target.avatarUrl = room.avatarUrl || "";
				changed = true;
			}
			if (
				room.avatarKey !== undefined &&
				(target.avatarKey || "") !== (room.avatarKey || "")
			) {
				target.avatarKey = room.avatarKey || "";
				changed = true;
			}
		}

		for (const channel of [...channels.value]) {
			if (channel.kind === "public") {
				continue;
			}
			if (!seen.has(`${channel.kind}:${channel.id}`)) {
				removeRoom(channel.kind, channel.id);
				changed = true;
				structural = true;
			}
		}
		for (const dm of [...dms.value]) {
			if (!seen.has(`dm:${dm.id}`)) {
				removeRoom("dm", dm.id);
				changed = true;
				structural = true;
			}
		}

		return { changed, structural };
	}

	function applySyncedReads(reads) {
		if (!Array.isArray(reads)) {
			return;
		}
		for (const read of reads) {
			const id = Number(read?.channelId);
			const cursor = Number(read?.lastReadMessageId || 0);
			if (!Number.isFinite(id)) {
				continue;
			}
			if (cursor > Number(lastSentRead.get(id) || 0)) {
				lastSentRead.set(id, cursor);
			}
			const target = findRoomByChannelId(id);
			if (target && cursor >= Number(target.lastMessage?.id || 0)) {
				target.unreadCount = 0;
				target.mentionCount = 0;
				target.previewTag = "";
			}
		}
	}

	async function catchUp(options = {}) {
		if (catchUpPromise) {
			const result = await catchUpPromise;
			const requestedSince = Number(options?.since || 0);
			// A cached room may hold messages older than the global sync cursor
			// (e.g. after clearing sync metadata only). Once the in-flight sync
			// settles, run one more pass from the cached watermark to fill gaps.
			if (
				Number.isFinite(requestedSince) &&
				requestedSince > 0 &&
				requestedSince < Number(syncCursor.value || 0)
			) {
				return catchUp(options);
			}
			return result;
		}
		catchUpPromise = (async () => {
			await hydrateSyncMeta();
			let needRefresh = false;
			let pages = 0;
			let sinceCursor = Number(syncCursor.value || 0);
			// An explicit per-room watermark wins even when it is older than the
			// global cursor, so cached rooms missing newer messages can catch up.
			const requestedSince = Number(options?.since || 0);
			if (Number.isFinite(requestedSince) && requestedSince > 0) {
				sinceCursor = requestedSince;
			}
			let sinceTime = syncSinceTime.value || "";
			const onProgress = () => {
				syncCursor.value = sinceCursor;
				persistSyncMeta();
			};
			try {
				while (pages < MAX_SYNC_PAGES) {
					pages += 1;
					const page = await api.syncMessages({
						since: sinceCursor,
						sinceTime: sinceTime || undefined,
						limit: SYNC_PAGE_SIZE,
					});
					const messages = Array.isArray(page?.messages) ? page.messages : [];
					const selfId = Number(getSessionUserId?.() || 0);

					for (const message of messages) {
						if (!message?.room) {
							continue;
						}
						const result = applyMessageToSidebar(message.room, message, {
							own: Number(message.sender?.id || 0) === selfId,
							incrementUnread: true,
						});
						if (!result.known) {
							needRefresh = true;
						}
					}

					if (Array.isArray(page?.deletedMessageIds)) {
						const deletedIds = page.deletedMessageIds
							.map((id) => Number(id))
							.filter((id) => Number.isFinite(id));
						if (deletedIds.length) {
							needRefresh = true;
							if (typeof options.onDeleted === "function") {
								await options.onDeleted(deletedIds);
							}
						}
					}

					if (Array.isArray(page?.rooms)) {
						const roomResult = applySyncRooms(page.rooms);
						if (roomResult.structural) {
							needRefresh = true;
						}
					}
					if (Array.isArray(page?.reads)) {
						applySyncedReads(page.reads);
					}
					if (page?.serverTime) {
						sinceTime = page.serverTime;
						syncSinceTime.value = page.serverTime;
					}

					const messageCursor = messages.reduce(
						(max, message) => Math.max(max, Number(message.id || 0)),
						0,
					);
					const cursorNumber = Math.max(
						Number(page?.cursor || 0),
						messageCursor,
					);
					const latestNumber = Number(page?.latestMessageId || 0);
					if (page?.hasMore) {
						if (cursorNumber > sinceCursor) {
							sinceCursor = cursorNumber;
						}
					} else {
						sinceCursor = Math.max(sinceCursor, cursorNumber, latestNumber);
					}
					onProgress();

					if (typeof options.onMessages === "function") {
						await options.onMessages(messages, page);
					}
					if (!page?.hasMore) {
						break;
					}
				}

				persistSyncMeta();
				if (needRefresh) {
					await refreshSidebar({ silent: true, force: true }).catch(
						() => {},
					);
				}
				return true;
			} catch (currentError) {
				onProgress();
				console.warn("sync failed", currentError);
				return false;
			} finally {
				catchUpPromise = null;
			}
		})();
		return catchUpPromise;
	}

	function scheduleReadFlush() {
		if (readTimer) {
			return;
		}
		readTimer = setTimeout(() => {
			readTimer = null;
			void flushReads();
		}, READ_FLUSH_DEBOUNCE_MS);
	}

	async function flushReads() {
		if (readTimer) {
			clearTimeout(readTimer);
			readTimer = null;
		}
		if (flushingReads) {
			if (pendingReads.size) {
				scheduleReadFlush();
			}
			return;
		}
		if (!pendingReads.size) {
			return;
		}

		const entries = [...pendingReads.entries()];
		pendingReads.clear();
		const reads = [];
		const previousValues = new Map();

		for (const [channelId, cursor] of entries) {
			const id = Number(channelId);
			const value = Number(cursor);
			const previous = Number(lastSentRead.get(id) || 0);
			if (!Number.isFinite(id) || !Number.isFinite(value) || value <= previous) {
				continue;
			}
			previousValues.set(id, previous);
			lastSentRead.set(id, value);
			reads.push({ channelId: id, lastReadMessageId: value });
		}

		if (!reads.length) {
			return;
		}

		flushingReads = true;
		try {
			await api.markReads(reads);
		} catch {
			for (const read of reads) {
				const previous = previousValues.get(read.channelId) || 0;
				if (
					Number(lastSentRead.get(read.channelId) || 0) ===
					read.lastReadMessageId
				) {
					if (previous > 0) {
						lastSentRead.set(read.channelId, previous);
					} else {
						lastSentRead.delete(read.channelId);
					}
				}
			}
		} finally {
			flushingReads = false;
			if (pendingReads.size) {
				scheduleReadFlush();
			}
		}
	}

	function queueRead(channelId, lastReadMessageId) {
		const id = Number(channelId);
		const cursor = Number(lastReadMessageId || 0);
		if (!Number.isFinite(id) || !Number.isFinite(cursor) || cursor <= 0) {
			return;
		}
		const target = findRoomByChannelId(id);
		if (target) {
			target.unreadCount = 0;
			target.mentionCount = 0;
			target.previewTag = "";
		}
		const previous = Math.max(
			Number(lastSentRead.get(id) || 0),
			Number(pendingReads.get(id) || 0),
		);
		if (cursor <= previous) {
			return;
		}
		pendingReads.set(id, cursor);
		scheduleReadFlush();
	}

	async function selectChannel(channel) {
		if (channel.kind === "public" && !channel.isMember) {
			await api.joinChannel(channel.id);
			channel.isMember = true;
			channel.memberCount = Number(channel.memberCount || 0) + 1;
			scheduleSidebarRefresh();
		}
		applyActiveChannel(channel);
	}

	async function openConversation(item) {
		if (item.kind === "dm") {
			selectDm(item.source);
			resetQuickActions();
			return;
		}
		await selectChannel(item.source);
		resetQuickActions();
	}

	async function openDmWithUser(user) {
		const payload = await api.openDm(user.id);
		await refreshSidebar({ silent: true, force: true });
		const dm =
			findRoom("dm", payload.dm?.id) ||
			payload.dm || {
				id: payload.id,
				otherUser: user,
				name: user.displayName,
			};
		selectDm(dm);
		resetQuickActions();
	}

	async function createGroup() {
		if (!createGroupForm.name.trim()) {
			error.value = "请填写群组名称。";
			return false;
		}

		groupSubmitting.value = true;
		error.value = "";
		try {
			const payload = await api.createGroup({
				name: createGroupForm.name.trim(),
				description: createGroupForm.description.trim(),
				kind: createGroupForm.kind,
				memberUserIds: createGroupForm.memberUserIds,
			});
			await refreshSidebar({ silent: true, force: true });
			const channel =
				findRoom(payload.channel?.kind || createGroupForm.kind, payload.channel?.id) ||
				payload.channel;
			if (channel) {
				applyActiveChannel(channel);
			}
			resetQuickActions();
			return true;
		} catch (currentError) {
			error.value = currentError.message;
			return false;
		} finally {
			groupSubmitting.value = false;
		}
	}

	function applyPreferencesChanged(channelId, settings) {
		const target = findRoomByChannelId(channelId);
		if (!target || !settings) {
			return;
		}
		const merged = {
			...(target.mySettings || {}),
			...settings
		};
		target.mySettings = merged;
	}

	function dispose() {
		if (refreshTimer) {
			clearTimeout(refreshTimer);
			refreshTimer = null;
		}
		if (readTimer) {
			clearTimeout(readTimer);
			readTimer = null;
		}
		void flushReads();
	}

	return {
		channels,
		dms,
		users,
		sidebarLoading,
		initialized,
		showQuickActions,
		quickActionMode,
		groupSubmitting,
		createGroupForm,
		groupVisibilityOptions,
		usersWithoutDm,
		userById,
		conversationItems,
		unreadTotal,
		formatListTime,
		toggleQuickActions,
		setQuickActionMode,
		resetQuickActions,
		refreshSidebar,
		scheduleSidebarRefresh,
		hydrateSyncMeta,
		persistSyncMeta,
		catchUp,
		openConversation,
		openDmWithUser,
		createGroup,
		applyInboxMessage,
		applyOwnMessage,
	applySyncRooms,
	applySyncedReads,
	removeRoom,
		hasRoom,
		getRoom,
		getReadCursor: (channelId) => {
			const id = Number(channelId);
			return Math.max(
				Number(lastSentRead.get(id) || 0),
				Number(pendingReads.get(id) || 0)
			);
		},
		queueRead,
		flushReads,
		applyPreferencesChanged,
		dispose,
	};
}
