import { computed, nextTick, onScopeDispose, ref, watch } from "vue";
import api from "../api.js";
import store from "../store.js";
import { shrinkImageFile } from "../image-utils.js";
import {
	collectAttachmentUrls,
	deleteCachedMediaUrls,
	deleteRoomMessages,
	loadRoomMessages,
	pruneMessagesBefore,
	saveRoomMessages,
} from "../local-cache.js";
import { confirmDialog } from "../utils/dialog.js";
import { checkUploadFile } from "../utils/uploadRules.js";
import { pendingSendBlockReason, planComposerSend } from "../utils/sendPlan.js";

const PAGE_SIZE = 50;
const PERSIST_DEBOUNCE_MS = 300;

function createClientMsgId() {
	try {
		if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
			return crypto.randomUUID();
		}
	} catch {
		// fall through
	}
	return `m-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;
}

export function useChatRoom({
	activeRoom,
	channels,
	users,
	session,
	error,
	refreshSidebar,
	canManageActiveRoom,
	syncGroupSettingsForm,
	groupSettingsForm,
	returnToConversationList,
	onMessageSent,
	replyTarget,
	syncNow,
}) {
	const groupMembers = ref([]);
	const messages = ref([]);
	const loading = ref(false);
	const loadingOlder = ref(false);
	const loadOlderError = ref("");
	const hasMoreOlder = ref(false);
	const memberLoading = ref(false);
	const memberError = ref("");
	const composerText = ref("");
	// Staged attachments: uploaded on pick but NEVER auto-sent. Sending fans
	// them out as one message per attachment (text/quote ride the first only).
	const pendingAttachments = ref([]);
	let pendingAttachmentSeq = 0;
	const uploadingAttachment = ref(false);
	const uploadingAttachmentName = ref("");
	const uploadErrors = ref([]);
	const inviteSubmitting = ref(false);
	const groupSettingsSaving = ref(false);
	const groupAvatarUploading = ref(false);
	const showGroupEditor = ref(false);
	const inviteUserId = ref("");
	const highlightMessageId = ref(0);

	const availableInviteUsers = computed(() => {
		const memberIds = new Set(
			groupMembers.value.map((member) => Number(member.id)),
		);
		return users.value.filter(
			(user) => !memberIds.has(Number(user.id)),
		);
	});

	const inviteUserOptions = computed(() =>
		availableInviteUsers.value.map((user) => ({
			value: String(user.id),
			label: user.displayName,
			description: `@${user.username}`,
		})),
	);

	function currentRoomKey() {
		const room = activeRoom.value;
		return room ? `${room.kind}:${room.id}` : "";
	}

	function currentUserId() {
		return Number(session.value?.userId || 0) || 0;
	}

	function messageTimeMs(message) {
		const parsed = Date.parse(message?.createdAt || "");
		return Number.isFinite(parsed) ? parsed : 0;
	}

	function filterByRetentionCutoff(list, cutoffIso) {
		const items = Array.isArray(list) ? list : [];
		const cutoffMs = Date.parse(cutoffIso || "");
		if (!Number.isFinite(cutoffMs) || cutoffMs <= 0) {
			return items;
		}
		return items.filter((item) => {
			const created = messageTimeMs(item);
			return !created || created >= cutoffMs;
		});
	}

	function latestServerMessageId(list) {
		let latest = 0;
		for (const item of Array.isArray(list) ? list : []) {
			if (typeof item?.id === "number" && item.id > latest) {
				latest = item.id;
			}
		}
		return latest;
	}

	// Merge a snapshot (server page or cached page) into existing in-memory
	// state: snapshot copies win, in-flight WS / optimistic bubbles that are
	// not part of the snapshot are preserved, deduped by server id and
	// clientMsgId.
	function mergeSnapshotMessages(snapshotList, existingList) {
		const mergedById = new Map();
		const seenClientIds = new Set();
		for (const item of Array.isArray(snapshotList) ? snapshotList : []) {
			if (!item) {
				continue;
			}
			if (typeof item.id === "number") {
				mergedById.set(item.id, item);
			}
			if (item.clientMsgId) {
				seenClientIds.add(item.clientMsgId);
			}
		}
		const extras = [];
		for (const item of Array.isArray(existingList) ? existingList : []) {
			if (!item) {
				continue;
			}
			if (typeof item.id === "number") {
				if (!mergedById.has(item.id)) {
					mergedById.set(item.id, item);
				}
				continue;
			}
			const cid = item.clientMsgId || "";
			if (cid && seenClientIds.has(cid)) {
				continue;
			}
			if (cid) {
				seenClientIds.add(cid);
			}
			extras.push(item);
		}
		const mergedServer = [...mergedById.values()].sort(
			(a, b) => Number(a.id) - Number(b.id),
		);
		return [...mergedServer, ...extras];
	}

	/* Local message cache persistence (debounced, per active room). */
	let persistTimer = null;
	let pendingPersist = null;

	function persistRoomSnapshot(snapshot) {
		if (!store.token || !Number(store.session?.userId || 0)) {
			return Promise.resolve(false);
		}
		const userId = Number(snapshot?.userId || 0) || currentUserId();
		if (!userId || !snapshot?.roomKey) {
			return Promise.resolve(false);
		}
		return saveRoomMessages(userId, snapshot.roomKey, {
			messages: snapshot.list,
			hasMoreOlder: snapshot.hasMoreOlder,
		}).catch(() => false);
	}

	async function flushQueuedPersist() {
		if (persistTimer) {
			clearTimeout(persistTimer);
			persistTimer = null;
		}
		const pending = pendingPersist;
		pendingPersist = null;
		if (!pending) {
			return false;
		}
		return persistRoomSnapshot(pending);
	}

	function persistCurrentMessages(options = {}) {
		// Never persist while a room load / context jump is in progress: the
		// list may still be empty or only a context window.
		if (loading.value) {
			return Promise.resolve(false);
		}
		const roomKey = currentRoomKey();
		if (!roomKey) {
			return Promise.resolve(false);
		}
		const snapshot = {
			userId: currentUserId(),
			roomKey,
			list: messages.value.slice(),
			hasMoreOlder: Boolean(hasMoreOlder.value),
		};
		const flushOtherRoom = () => {
			if (pendingPersist && pendingPersist.roomKey !== roomKey) {
				const pending = pendingPersist;
				pendingPersist = null;
				void persistRoomSnapshot(pending);
			}
		};
		if (options?.immediate) {
			if (persistTimer) {
				clearTimeout(persistTimer);
				persistTimer = null;
			}
			flushOtherRoom();
			pendingPersist = null;
			return persistRoomSnapshot(snapshot);
		}
		flushOtherRoom();
		pendingPersist = snapshot;
		if (persistTimer) {
			clearTimeout(persistTimer);
		}
		persistTimer = setTimeout(() => {
			persistTimer = null;
			void flushQueuedPersist();
		}, PERSIST_DEBOUNCE_MS);
		return Promise.resolve(true);
	}

	function cancelQueuedPersist(roomKey) {
		if (pendingPersist?.roomKey !== roomKey) {
			return;
		}
		pendingPersist = null;
		if (persistTimer) {
			clearTimeout(persistTimer);
			persistTimer = null;
		}
	}

	onScopeDispose(() => {
		void flushQueuedPersist();
	});

	// Per-room composer drafts: text, reply target and staged attachments
	// survive switching rooms and come back when the room is reopened. Draft
	// text is also persisted per user so it survives reloads / navigation.
	const replyTargetRef = replyTarget || ref(null);
	const drafts = new Map();
	let draftRoomKey = "";
	let draftPersistTimer = null;
	const draftStorageKey = `bilinchat.drafts.${Number(session.value?.userId || 0) || "guest"}`;

	function readStoredDrafts() {
		try {
			if (typeof localStorage === "undefined") {
				return {};
			}
			const parsed = JSON.parse(localStorage.getItem(draftStorageKey) || "{}");
			return parsed && typeof parsed === "object" && !Array.isArray(parsed)
				? parsed
				: {};
		} catch {
			return {};
		}
	}

	function persistDrafts() {
		try {
			if (typeof localStorage === "undefined") {
				return;
			}
			const payload = {};
			for (const [key, draft] of drafts) {
				const text = String(draft?.text || "");
				if (text) {
					payload[key] = { text };
				}
			}
			if (Object.keys(payload).length) {
				localStorage.setItem(draftStorageKey, JSON.stringify(payload));
			} else {
				localStorage.removeItem(draftStorageKey);
			}
		} catch {
			// ignore storage failures (quota, privacy mode, ...)
		}
	}

	function scheduleDraftPersist() {
		if (draftPersistTimer) {
			clearTimeout(draftPersistTimer);
		}
		draftPersistTimer = setTimeout(() => {
			draftPersistTimer = null;
			saveCurrentDraft();
		}, 250);
	}

	// Hydrate persisted text drafts so they are available on the first room open.
	for (const [key, draft] of Object.entries(readStoredDrafts())) {
		const text = typeof draft?.text === "string" ? draft.text : "";
		if (key && text) {
			drafts.set(key, { text, attachments: [], replyTarget: null });
		}
	}

	function saveCurrentDraft() {
		if (draftPersistTimer) {
			clearTimeout(draftPersistTimer);
			draftPersistTimer = null;
		}
		if (!draftRoomKey) {
			return;
		}
		const attachments = pendingAttachments.value
			.filter((item) => item && item.status !== "uploading")
			.map((item) => ({ ...item }));
		const reply = replyTargetRef.value || null;
		if (!composerText.value && !attachments.length && !reply) {
			drafts.delete(draftRoomKey);
			persistDrafts();
			return;
		}
		drafts.set(draftRoomKey, {
			text: composerText.value,
			attachments,
			replyTarget: reply,
		});
		persistDrafts();
	}

	function restoreDraft(roomKey) {
		const draft = drafts.get(roomKey);
		composerText.value = draft?.text || "";
		pendingAttachments.value = draft?.attachments
			? draft.attachments.map((item) => ({ ...item }))
			: [];
		replyTargetRef.value = draft?.replyTarget || null;
	}

	watch(composerText, () => {
		if (draftRoomKey) {
			scheduleDraftPersist();
		}
	});

	function resetComposerTransient() {
		uploadingAttachment.value = false;
		uploadingAttachmentName.value = "";
		uploadErrors.value = [];
	}

	/** Called when the active room is closed: keep the draft, clear the composer. */
	function leaveActiveRoomDraft() {
		saveCurrentDraft();
		draftRoomKey = "";
		composerText.value = "";
		pendingAttachments.value = [];
		replyTargetRef.value = null;
		resetComposerTransient();
	}

	function isOwnMessage(message) {
		return Number(message.sender?.id) === Number(session.value?.userId);
	}

	function formatTime(value) {
		if (!value) {
			return "";
		}
		const date = new Date(value);
		if (Number.isNaN(date.getTime())) {
			return "";
		}
		const now = new Date();
		const pad = (number) => String(number).padStart(2, "0");
		const sameDay =
			date.getFullYear() === now.getFullYear() &&
			date.getMonth() === now.getMonth() &&
			date.getDate() === now.getDate();
		const time = `${pad(date.getHours())}:${pad(date.getMinutes())}`;
		if (sameDay) {
			return time;
		}
		if (date.getFullYear() === now.getFullYear()) {
			return `${date.getMonth() + 1}/${date.getDate()} ${time}`;
		}
		return `${date.getFullYear()}/${date.getMonth() + 1}/${date.getDate()} ${time}`;
	}

	async function loadMessages(options = {}) {
		const room = activeRoom.value;
		if (!room) {
			return;
		}
		const roomKey = currentRoomKey();
		const forceNetwork = Boolean(options?.forceNetwork);
		// Write any queued snapshot for the previous room before resetting state.
		void flushQueuedPersist();
		const switchingRoom = draftRoomKey !== roomKey;
		if (switchingRoom) {
			saveCurrentDraft();
			restoreDraft(roomKey);
		}
		draftRoomKey = roomKey;
		messages.value = [];
		groupMembers.value = [];
		hasMoreOlder.value = false;
		loadingOlder.value = false;
		loadOlderError.value = "";
		memberError.value = "";
		loading.value = true;
		if (switchingRoom) {
			memberLoading.value = false;
			resetComposerTransient();
		}
		showGroupEditor.value = false;
		inviteUserId.value = "";
		highlightMessageId.value = 0;
		error.value = "";
		const userId = currentUserId();
		try {
			if (!forceNetwork) {
				const cached = await loadRoomMessages(userId, roomKey);
				if (currentRoomKey() !== roomKey) {
					return;
				}
				if (cached && Array.isArray(cached.messages) && cached.messages.length) {
					// Stale optimistic bubbles from a previous page session can never
					// settle, so drop them when hydrating.
					const cachedList = cached.messages.filter(
						(item) => item && !item.pending,
					);
					if (cachedList.length) {
						messages.value = mergeSnapshotMessages(
							cachedList,
							messages.value,
						);
						hasMoreOlder.value = Boolean(cached.hasMoreOlder);
						loading.value = false;
						await persistCurrentMessages({ immediate: true });
						if (currentRoomKey() !== roomKey) {
							return;
						}
						// Local-first: render cache instantly, then pull anything new
						// incrementally. Sync failures keep the cached view intact.
						const sinceId = latestServerMessageId(cachedList);
						Promise.resolve(syncNow?.({ since: sinceId })).catch(() => {});
						return;
					}
				}
			}
			const payload = await api.getMessages(
				room.kind,
				room.id,
				null,
				PAGE_SIZE,
			);
			if (currentRoomKey() !== roomKey) {
				return;
			}
			const list = filterByRetentionCutoff(
				payload?.messages,
				payload?.retentionCutoff,
			);
			messages.value = mergeSnapshotMessages(list, messages.value);
			if (payload?.settings && activeRoom.value) {
				activeRoom.value.mySettings = payload.settings;
			}
			hasMoreOlder.value =
				typeof payload?.hasMore === "boolean"
					? payload.hasMore
					: list.length >= PAGE_SIZE;
			if (payload?.retentionCutoff) {
				const removed = await pruneMessagesBefore(
					userId,
					payload.retentionCutoff,
					{ roomKeys: [roomKey] },
				);
				if (currentRoomKey() !== roomKey) {
					return;
				}
				if (removed.length) {
					await deleteCachedMediaUrls(collectAttachmentUrls(removed));
				}
			}
			if (currentRoomKey() !== roomKey) {
				return;
			}
			loading.value = false;
			void persistCurrentMessages({ immediate: true });
		} catch (currentError) {
			if (currentRoomKey() === roomKey) {
				error.value = currentError.message;
			}
		} finally {
			if (currentRoomKey() === roomKey) {
				loading.value = false;
			}
		}
	}

	async function loadOlder() {
		const room = activeRoom.value;
		if (!room || loadingOlder.value || !hasMoreOlder.value) {
			return 0;
		}
		const roomKey = currentRoomKey();
		const firstServerMessage = messages.value.find(
			(item) => typeof item.id === "number",
		);
		if (!firstServerMessage) {
			return 0;
		}
		loadOlderError.value = "";
		loadingOlder.value = true;
		try {
			const payload = await api.getMessages(
				room.kind,
				room.id,
				firstServerMessage.id,
				PAGE_SIZE,
			);
			if (currentRoomKey() !== roomKey) {
				return 0;
			}
			const older = Array.isArray(payload?.messages) ? payload.messages : [];
			const cutoffMs = Date.parse(payload?.retentionCutoff || "");
			const hasCutoff = Number.isFinite(cutoffMs) && cutoffMs > 0;
			const filtered = filterByRetentionCutoff(older, payload?.retentionCutoff);
			const droppedExpired = filtered.length < older.length;
			const knownIds = new Set(
				messages.value
					.filter((item) => typeof item.id === "number")
					.map((item) => item.id),
			);
			const fresh = filtered.filter((item) => !knownIds.has(item.id));
			messages.value = [...fresh, ...messages.value];
			const reportedHasMore =
				typeof payload?.hasMore === "boolean"
					? payload.hasMore
					: older.length >= PAGE_SIZE;
			// If retention already trimmed the oldest page, nothing older survives
			// on the server either, so stop offering "load older".
			hasMoreOlder.value =
				hasCutoff && droppedExpired ? false : reportedHasMore;
			void persistCurrentMessages({ immediate: true });
			return fresh.length;
		} catch (currentError) {
			if (currentRoomKey() === roomKey) {
				loadOlderError.value = currentError.message || "加载更早消息失败";
			}
			return 0;
		} finally {
			if (currentRoomKey() === roomKey) {
				loadingOlder.value = false;
			}
		}
	}

	async function loadMembers() {
		const room = activeRoom.value;
		if (!room || room.kind === "dm") {
			groupMembers.value = [];
			memberError.value = "";
			return;
		}
		const roomKey = currentRoomKey();
		memberLoading.value = true;
		memberError.value = "";
		try {
			const payload = await api.getChannelMembers(room.id);
			if (currentRoomKey() !== roomKey) {
				return;
			}
			groupMembers.value = Array.isArray(payload?.members)
				? payload.members
				: [];
			if (room) {
				room.canManage = Boolean(payload?.room?.canManage);
				room.canModerate = Boolean(payload?.room?.canModerate ?? payload?.room?.canManage);
				room.myRole = payload?.room?.myRole || "";
				room.memberCount = groupMembers.value.length;
				if (payload?.room?.name) {
					room.name = payload.room.name;
				}
				room.description = payload?.room?.description ?? room.description ?? "";
				room.announcement = payload?.room?.announcement ?? room.announcement ?? "";
				room.announcementUpdatedAt = payload?.room?.announcementUpdatedAt || null;
				room.avatarUrl = payload?.room?.avatarUrl || "";
				room.avatarKey = payload?.room?.avatarKey || "";
			}
			syncGroupSettingsForm();
		} catch (currentError) {
			if (currentRoomKey() === roomKey) {
				memberError.value = currentError.message || "加载成员失败";
			}
		} finally {
			if (currentRoomKey() === roomKey) {
				memberLoading.value = false;
			}
		}
	}

	/**
	 * Merge a server message into the active room stream.
	 * Returns 'added' | 'replaced' | 'duplicate' | 'ignored'.
	 */
	function receiveMessage(message) {
		if (!activeRoom.value || !message) {
			return "ignored";
		}
		const hasServerMessage = messages.value.some(
			(item) => typeof item.id === "number" && item.id === message.id,
		);
		const clientMsgId = message.clientMsgId || "";
		const optimisticIndex = clientMsgId
			? messages.value.findIndex(
					(item) =>
						(item.pending || item.failed) &&
						item.clientMsgId === clientMsgId,
				)
			: -1;

		if (hasServerMessage) {
			if (optimisticIndex >= 0) {
				messages.value.splice(optimisticIndex, 1);
				persistCurrentMessages();
			}
			return "duplicate";
		}

		if (optimisticIndex >= 0) {
			messages.value[optimisticIndex] = message;
			persistCurrentMessages();
			return "replaced";
		}

		const insertAt = messages.value.findIndex(
			(item) => typeof item.id === "number" && item.id > message.id,
		);
		if (insertAt === -1) {
			messages.value.push(message);
		} else {
			messages.value.splice(insertAt, 0, message);
		}
		persistCurrentMessages();
		return "added";
	}

	function settleOptimistic(clientMsgId, serverMessage) {
		const localIndex = messages.value.findIndex(
			(item) =>
				item.clientMsgId === clientMsgId &&
				(item.pending || item.failed),
		);
		if (localIndex >= 0) {
			messages.value.splice(localIndex, 1);
		}
		if (
			messages.value.some(
				(item) => typeof item.id === "number" && item.id === serverMessage.id,
			)
		) {
			return;
		}
		const insertAt = messages.value.findIndex(
			(item) => typeof item.id === "number" && item.id > serverMessage.id,
		);
		if (insertAt === -1) {
			messages.value.push(serverMessage);
		} else {
			messages.value.splice(insertAt, 0, serverMessage);
		}
	}

	async function deliverOptimistic(local, roomSnapshot, roomKey) {
		try {
			const payloadQuote =
				local.quotePayload !== undefined ? local.quotePayload : local.quote || null;
			const payload = await api.sendMessage({
				channelId: Number(roomSnapshot.id),
				kind: roomSnapshot.kind,
				clientMsgId: local.clientMsgId,
				content: local.content || "",
				attachment: local.attachment || null,
				quote: payloadQuote || null,
				mentionAll: Boolean(local.mentionAll),
				mentionUserIds: Array.isArray(local.mentionUserIds) ? local.mentionUserIds : [],
			});
			const serverMessage = payload?.message;
			if (!serverMessage) {
				throw new Error("服务器未返回消息");
			}
			if (currentRoomKey() === roomKey) {
				settleOptimistic(local.clientMsgId, serverMessage);
				persistCurrentMessages();
			}
			onMessageSent?.(roomSnapshot, serverMessage);
			return true;
		} catch (currentError) {
			if (currentRoomKey() !== roomKey) {
				return false;
			}
			const target = messages.value.find(
				(item) =>
					item.clientMsgId === local.clientMsgId && (item.pending || item.failed),
			);
			if (target) {
				target.pending = false;
				target.failed = true;
				target.error = currentError.message || "发送失败";
				persistCurrentMessages();
			}
			return false;
		}
	}

	/**
	 * Send a message (or a batch of staged-attachment messages) into the active
	 * room. options: { content?, attachments?, quote?, optimisticQuote?,
	 * mentionAll?, mentionUserIds?, keepDraft? }
	 *
	 * With staged attachments the submit fans out into N messages, one per
	 * attachment; text/quote/mentions ride ONLY the first message (see
	 * planComposerSend in utils/sendPlan.js). Returns true only when every
	 * planned message was accepted by the server.
	 */
	async function sendMessage(options = {}) {
		const room = activeRoom.value;
		if (!room) {
			return false;
		}
		const stagingInPlay = options.attachments === undefined && pendingAttachments.value.length;
		if (stagingInPlay) {
			const blockReason = pendingSendBlockReason(pendingAttachments.value);
			if (blockReason) {
				error.value = blockReason;
				return false;
			}
		}
		const content = (
			options.content !== undefined ? String(options.content || "") : composerText.value
		).trim();
		const payloadQuote = options.quote || null;
		const optimisticQuote =
			options.optimisticQuote !== undefined ? options.optimisticQuote : payloadQuote;
		const stagedItems =
			options.attachments !== undefined
				? (Array.isArray(options.attachments) ? options.attachments.filter(Boolean) : [])
				: pendingAttachments.value
						.filter((item) => item?.status === "ready")
						.map((item) => item.attachment)
						.filter(Boolean);

		const plan = planComposerSend({
			content,
			quote: payloadQuote,
			mentionAll: Boolean(options.mentionAll) && room.kind !== "dm",
			mentionUserIds: Array.isArray(options.mentionUserIds) ? options.mentionUserIds : [],
			attachments: stagedItems,
		});
		if (!plan.length) {
			return false;
		}
		const maxLength = Number(store.features?.maxMessageLength || 4000);
		if (content.length > maxLength) {
			error.value = `消息过长，最多 ${maxLength} 个字符。`;
			return false;
		}

		const roomKey = currentRoomKey();
		const self = session.value || {};
		const selfId = Number(self.userId || 0);
		const myMember = groupMembers.value.find((item) => Number(item.id) === selfId);
		const deliveries = [];
		for (const item of plan) {
			const clientMsgId = createClientMsgId();
			const isFirst = item === plan[0];
			const optimistic = {
				id: `local-${clientMsgId}`,
				clientMsgId,
				content: item.content,
				attachment: item.attachment,
				quote: isFirst ? (optimisticQuote || null) : null,
				quotePayload: isFirst ? (payloadQuote || null) : null,
				mentionAll: Boolean(item.mentionAll),
				mentionedUserIds: Array.isArray(item.mentionUserIds) ? item.mentionUserIds : [],
				createdAt: new Date().toISOString(),
				sender: {
					id: selfId,
					username: self.username || "",
					displayName: myMember?.nickname || myMember?.displayName || self.displayName || self.username || "我",
					globalDisplayName: self.displayName || self.username || "",
					title: myMember?.title || "",
					level: Number(myMember?.level || 0),
					avatarUrl: self.avatarUrl || "",
				},
				pending: true,
				failed: false,
				error: "",
			};
			messages.value.push(optimistic);
			deliveries.push(
				deliverOptimistic(
					optimistic,
					{ id: room.id, kind: room.kind, name: room.name, otherUser: room.otherUser },
					roomKey,
				),
			);
		}
		persistCurrentMessages();
		if (!options.keepDraft) {
			composerText.value = "";
		}
		if (options.attachments === undefined && pendingAttachments.value.length) {
			pendingAttachments.value = [];
		}
		if (!options.keepDraft && draftRoomKey === roomKey) {
			drafts.delete(roomKey);
			persistDrafts();
		}
		error.value = "";

		const results = await Promise.all(deliveries);
		return results.every(Boolean);
	}

	async function jumpToMessage(messageId) {
		const room = activeRoom.value;
		const targetId = Number(messageId);
		if (!room || !Number.isInteger(targetId) || targetId <= 0) {
			return false;
		}
		const roomKey = currentRoomKey();
		const existing = messages.value.some(
			(item) => typeof item.id === "number" && item.id === targetId,
		);
		if (existing) {
			highlightMessageId.value = 0;
			await nextTick();
			highlightMessageId.value = targetId;
			return true;
		}
		loading.value = true;
		error.value = "";
		try {
			const payload = await api.getMessageContext(room.id, targetId, 25);
			if (currentRoomKey() !== roomKey) {
				return false;
			}
			messages.value = Array.isArray(payload?.messages) ? payload.messages : [];
			hasMoreOlder.value = Boolean(payload?.hasMoreBefore);
			highlightMessageId.value = 0;
			await nextTick();
			highlightMessageId.value = targetId;
			return messages.value.length > 0;
		} catch (currentError) {
			if (currentRoomKey() === roomKey) {
				error.value = currentError.message || "定位消息失败";
			}
			return false;
		} finally {
			if (currentRoomKey() === roomKey) {
				loading.value = false;
			}
		}
	}

	async function retryMessage(localMessage) {
		const room = activeRoom.value;
		if (!room || !localMessage?.clientMsgId || !localMessage.failed) {
			return;
		}
		localMessage.pending = true;
		localMessage.failed = false;
		localMessage.error = "";
		persistCurrentMessages();
		await deliverOptimistic(
			localMessage,
			{ id: room.id, kind: room.kind, name: room.name, otherUser: room.otherUser },
			currentRoomKey(),
		);
	}

	function discardFailed(localMessage) {
		if (!localMessage?.clientMsgId) {
			return;
		}
		messages.value = messages.value.filter(
			(item) =>
				!(
					item.clientMsgId === localMessage.clientMsgId &&
					(item.failed || item.pending === false)
				),
		);
		persistCurrentMessages();
	}

	function formatUploadFailures(failures) {
		return (failures || [])
			.map((item) => `${item.name || "附件"}：${item.message}`)
			.join("；");
	}

	/**
	 * Stage files for the pending-attachments tray. Files are validated and
	 * uploaded immediately, but NEVER auto-sent: the user presses Send to fan
	 * them out (one message per attachment, text/quote on the first only).
	 */
	async function stageFiles(inputFiles) {
		const files = Array.from(inputFiles || []).filter(Boolean);
		if (!files.length) {
			return;
		}
		const room = activeRoom.value;
		if (!room) {
			return;
		}
		if (store.features?.uploads === false) {
			error.value = "当前站点未启用文件上传。";
			return;
		}
		if (uploadingAttachment.value) {
			error.value = "附件上传中，请稍候。";
			return;
		}
		const roomKey = currentRoomKey();
		const failures = [];
		const validFiles = [];
		for (const file of files) {
			const check = checkUploadFile(file, store.features || {});
			if (check.ok) {
				validFiles.push(file);
			} else {
				failures.push({ name: file.name || "附件", message: check.message });
			}
		}
		// Keep validation failures visible right away while the valid files upload.
		uploadErrors.value = failures;
		error.value = failures.length ? formatUploadFailures(failures) : "";
		if (!validFiles.length) {
			return;
		}

		const items = validFiles.map((file) => {
			pendingAttachmentSeq += 1;
			return {
				id: `pending-${pendingAttachmentSeq}`,
				name: file.name || "附件",
				type: file.type || "",
				size: Number(file.size || 0),
				status: "uploading",
				error: "",
				file,
				attachment: null,
			};
		});
		pendingAttachments.value = [...pendingAttachments.value, ...items];
		uploadingAttachment.value = true;
		try {
			for (let index = 0; index < items.length; index += 1) {
				const item = items[index];
				if (currentRoomKey() !== roomKey) {
					return;
				}
				uploadingAttachmentName.value = `正在上传 ${index + 1}/${items.length}：${item.name}`;
				try {
					const payload = await api.uploadFile(item.file, { purpose: "attachment" });
					if (currentRoomKey() !== roomKey) {
						return;
					}
					if (!payload?.file) {
						throw new Error("上传失败");
					}
					item.attachment = payload.file;
					item.status = "ready";
					item.error = "";
				} catch (currentError) {
					item.status = "failed";
					item.error = currentError?.message || "上传失败";
					failures.push({ name: item.name, message: item.error });
				}
				pendingAttachments.value = [...pendingAttachments.value];
			}
		} finally {
			uploadingAttachment.value = false;
			uploadingAttachmentName.value = "";
			uploadErrors.value = failures;
			if (failures.length) {
				error.value = formatUploadFailures(failures);
			}
		}
	}

	function removePendingAttachment(id) {
		pendingAttachments.value = pendingAttachments.value.filter((item) => item.id !== id);
	}

	async function retryPendingAttachment(id) {
		const item = pendingAttachments.value.find((entry) => entry.id === id);
		if (!item || item.status === "uploading") {
			return;
		}
		const roomKey = currentRoomKey();
		item.status = "uploading";
		item.error = "";
		pendingAttachments.value = [...pendingAttachments.value];
		uploadingAttachment.value = true;
		try {
			const payload = await api.uploadFile(item.file, { purpose: "attachment" });
			if (currentRoomKey() !== roomKey) {
				return;
			}
			if (!payload?.file) {
				throw new Error("上传失败");
			}
			item.attachment = payload.file;
			item.status = "ready";
		} catch (currentError) {
			item.status = "failed";
			item.error = currentError?.message || "上传失败";
			uploadErrors.value = [
				...uploadErrors.value.filter((entry) => entry.name !== item.name),
				{ name: item.name, message: item.error },
			];
			error.value = formatUploadFailures([{ name: item.name, message: item.error }]);
		} finally {
			uploadingAttachment.value = false;
			pendingAttachments.value = [...pendingAttachments.value];
		}
	}

	function openGroupEditor() {
		if (!canManageActiveRoom.value) {
			return;
		}
		syncGroupSettingsForm();
		showGroupEditor.value = true;
	}

	function closeGroupEditor() {
		showGroupEditor.value = false;
	}

	async function inviteMember() {
		if (
			!activeRoom.value ||
			activeRoom.value.kind === "dm" ||
			!inviteUserId.value
		) {
			return;
		}
		inviteSubmitting.value = true;
		error.value = "";
		try {
			const payload = await api.inviteChannelMembers(activeRoom.value.id, [
				Number(inviteUserId.value),
			]);
			groupMembers.value = Array.isArray(payload?.members)
				? payload.members
				: [];
			activeRoom.value.memberCount = groupMembers.value.length;
			inviteUserId.value = "";
			await refreshSidebar({ silent: true, force: true });
		} catch (currentError) {
			error.value = currentError.message;
		} finally {
			inviteSubmitting.value = false;
		}
	}

	async function removeMember(member) {
		if (!activeRoom.value || activeRoom.value.kind === "dm") {
			return;
		}
		if (
			!(await confirmDialog({
				title: "移出成员",
				message: `确定将 ${member.displayName} 移出群组吗？`,
				confirmText: "移出群组",
				tone: "danger",
			}))
		) {
			return;
		}
		try {
			const payload = await api.removeChannelMember(
				activeRoom.value.id,
				member.id,
			);
			groupMembers.value = Array.isArray(payload?.members)
				? payload.members
				: [];
			activeRoom.value.memberCount = groupMembers.value.length;
			await refreshSidebar({ silent: true, force: true });
		} catch (currentError) {
			error.value = currentError.message;
		}
	}

	async function deleteGroup() {
		if (!activeRoom.value || activeRoom.value.kind === "dm") {
			return;
		}
		if (
			!(await confirmDialog({
				title: "删除群组",
				message: `确定删除群组「${activeRoom.value.name}」吗？此操作不可恢复。`,
				confirmText: "删除群组",
				tone: "danger",
			}))
		) {
			return;
		}
		try {
			const roomKey = currentRoomKey();
			const userId = currentUserId();
			const removedMessages = messages.value.slice();
			await api.deleteOwnedChannel(activeRoom.value.id);
			activeRoom.value = null;
			messages.value = [];
			groupMembers.value = [];
			showGroupEditor.value = false;
			cancelQueuedPersist(roomKey);
			if (userId && roomKey) {
				void deleteRoomMessages(userId, roomKey);
				void deleteCachedMediaUrls(collectAttachmentUrls(removedMessages));
			}
			returnToConversationList();
			await refreshSidebar({ silent: true, force: true });
		} catch (currentError) {
			error.value = currentError.message;
		}
	}

	async function uploadGroupAvatarFile(file) {
		if (!file || !activeRoom.value) {
			return;
		}
		if (store.features?.uploads === false) {
			error.value = "当前站点未启用文件上传。";
			return;
		}
		groupAvatarUploading.value = true;
		error.value = "";
		try {
			const smallFile = await shrinkImageFile(file, { maxSize: 512 });
			const payload = await api.uploadFile(smallFile, { purpose: "avatar" });
			if (!payload?.file) {
				throw new Error("头像上传失败");
			}
			groupSettingsForm.avatarUrl = payload.file.url;
			groupSettingsForm.avatarKey = payload.file.key;
		} catch (currentError) {
			error.value = currentError.message;
		} finally {
			groupAvatarUploading.value = false;
		}
	}

	async function saveGroupSettings() {
		if (!activeRoom.value || activeRoom.value.kind === "dm") {
			return;
		}
		const name = groupSettingsForm.name.trim();
		if (!name) {
			error.value = "请填写群组名称。";
			return;
		}
		if (name.length > 60) {
			error.value = "群组名称最多 60 个字符。";
			return;
		}
		groupSettingsSaving.value = true;
		error.value = "";
		try {
			const description = String(groupSettingsForm.description || "").trim();
			const announcement = String(groupSettingsForm.announcement || "").trim();
			const payload = await api.updateChannel(activeRoom.value.id, {
				name,
				description,
				announcement,
				avatarKey: groupSettingsForm.avatarKey || null,
			});
			if (payload?.channel) {
				activeRoom.value.name = payload.channel.name;
				activeRoom.value.description = payload.channel.description ?? description;
				activeRoom.value.announcement = payload.channel.announcement ?? announcement;
				activeRoom.value.announcementUpdatedAt = payload.channel.announcementUpdatedAt || null;
				activeRoom.value.avatarKey = payload.channel.avatarKey || "";
				activeRoom.value.avatarUrl = payload.channel.avatarUrl || "";
				groupSettingsForm.name = activeRoom.value.name;
				groupSettingsForm.description = activeRoom.value.description;
				groupSettingsForm.announcement = activeRoom.value.announcement;
				groupSettingsForm.avatarKey = activeRoom.value.avatarKey || "";
				groupSettingsForm.avatarUrl = activeRoom.value.avatarUrl || "";
			}
			const channel = channels.value.find(
				(item) => Number(item.id) === Number(activeRoom.value.id),
			);
			if (channel) {
				channel.name = activeRoom.value.name;
				channel.description = activeRoom.value.description;
				channel.announcement = activeRoom.value.announcement;
				channel.avatarKey = activeRoom.value.avatarKey || "";
				channel.avatarUrl = activeRoom.value.avatarUrl || "";
			}
			closeGroupEditor();
			await refreshSidebar({ silent: true, force: true });
		} catch (currentError) {
			error.value = currentError.message;
		} finally {
			groupSettingsSaving.value = false;
		}
	}

	async function leaveGroup() {
		if (!activeRoom.value || activeRoom.value.kind === "dm") {
			return false;
		}
		if (
			!(await confirmDialog({
				title: "退出群组",
				message: `确定退出群组「${activeRoom.value.name}」吗？退出后将不再接收该群消息。`,
				confirmText: "退出群组",
				tone: "danger",
			}))
		) {
			return false;
		}
		error.value = "";
		try {
			const roomKey = currentRoomKey();
			const userId = currentUserId();
			const removedMessages = messages.value.slice();
			await api.leaveChannel(activeRoom.value.id);
			activeRoom.value = null;
			messages.value = [];
			groupMembers.value = [];
			cancelQueuedPersist(roomKey);
			if (userId && roomKey) {
				void deleteRoomMessages(userId, roomKey);
				void deleteCachedMediaUrls(collectAttachmentUrls(removedMessages));
			}
			returnToConversationList();
			await refreshSidebar({ silent: true, force: true });
			return true;
		} catch (currentError) {
			error.value = currentError.message;
			return false;
		}
	}

	async function transferGroupOwner(userId) {
		if (!activeRoom.value || activeRoom.value.kind === "dm") {
			return false;
		}
		const target = groupMembers.value.find((item) => Number(item.id) === Number(userId));
		if (
			!(await confirmDialog({
				title: "转让群主",
				message: `确定将群主转让给「${target?.displayName || userId}」吗？转让后你将不再拥有群主权限。`,
				confirmText: "转让群主",
				tone: "danger",
			}))
		) {
			return false;
		}
		try {
			const payload = await api.transferChannelOwner(activeRoom.value.id, Number(userId));
			groupMembers.value = Array.isArray(payload?.members) ? payload.members : groupMembers.value;
			await loadMembers();
			await refreshSidebar({ silent: true, force: true });
			return true;
		} catch (currentError) {
			error.value = currentError.message || "转让群主失败";
			throw currentError;
		}
	}

	return {
		groupMembers,
		messages,
		highlightMessageId,
		loading,
		loadingOlder,
		loadOlderError,
		hasMoreOlder,
		memberLoading,
		memberError,
		composerText,
		pendingAttachments,
		uploadingAttachment,
		uploadingAttachmentName,
		uploadErrors,
		inviteSubmitting,
		groupSettingsSaving,
		groupAvatarUploading,
		showGroupEditor,
		inviteUserId,
		availableInviteUsers,
		inviteUserOptions,
		formatTime,
		isOwnMessage,
		loadMessages,
		loadOlder,
		loadMembers,
		persistCurrentMessages,
		leaveActiveRoomDraft,
		receiveMessage,
		sendMessage,
		retryMessage,
		discardFailed,
		stageFiles,
		removePendingAttachment,
		retryPendingAttachment,
		openGroupEditor,
		closeGroupEditor,
		inviteMember,
		removeMember,
		deleteGroup,
		uploadGroupAvatarFile,
		saveGroupSettings,
		jumpToMessage,
		leaveGroup,
		transferGroupOwner,
	};
}
