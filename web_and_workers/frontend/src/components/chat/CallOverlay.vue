<script setup>
import { computed, onBeforeUnmount, ref, watch } from 'vue';
import UiAvatar from '../ui/Avatar.vue';
import CallMediaStage from './CallMediaStage.vue';
import { useCallMedia } from '../../composables/useCallMedia.js';
import { acquireCallSession } from '../../utils/mediaControl.js';

const props = defineProps({
	open: { type: Boolean, default: false },
	minimized: { type: Boolean, default: false },
	call: { type: Object, default: null },
	authToken: { type: String, default: '' },
	synthetic: { type: Boolean, default: false },
	ending: { type: Boolean, default: false },
	endError: { type: String, default: '' },
	room: { type: Object, default: null },
	ownName: { type: String, default: '我' },
	ownAvatar: { type: String, default: '' }
});

const emit = defineEmits(['hangup', 'minimize']);

const media = useCallMedia();
const leaveBusy = ref(false);

// Only the explicit Worker 503 CALL_NOT_CONFIGURED fallback (synthetic + no
// token) may render the clearly labelled state-only mode.
const mediaNotConfigured = ref(false);
const stateOnly = computed(() => mediaNotConfigured.value || (Boolean(props.synthetic) && !props.authToken));

const callLabel = computed(() => {
	if (props.call?.kind === 'screen') return '屏幕共享';
	if (props.call?.kind === 'video') return '视频通话';
	return '语音通话';
});

const remoteCount = computed(() => (media.remotes ? media.remotes.length : 0));
const canUseMedia = computed(() => !stateOnly.value && media.phase === 'joined');
const isEnded = computed(() => media.phase === 'ended');

const statusText = computed(() => {
	if (stateOnly.value) return props.ending ? '正在结束通话…' : '仅通话状态（无媒体）';
	if (props.ending) return '正在结束通话…';
	if (media.phase === 'connecting') return '正在接入通话…';
	if (media.phase === 'error') return '通话连接失败';
	if (media.phase === 'ended') return media.roomNotice?.text || '通话已结束';
	if (media.phase === 'reconnecting') {
		return media.roomNotice?.text || '连接中断，正在重新连接…';
	}
	if (media.phase === 'joined') {
		if (remoteCount.value === 0) return '等待对方接听…';
		return `通话中 · ${remoteCount.value + 1} 人`;
	}
	return '准备通话…';
});

const deviceErrors = computed(() => {
	const list = [];
	for (const kind of ['audio', 'video', 'screen']) {
		const info = media.errors?.[kind];
		if (info?.text) {
			list.push({ kind, text: info.text, reason: info.reason || '', retryable: info.retryable !== false });
		}
	}
	return list;
});

const micLabel = computed(() => {
	if (stateOnly.value) return '麦克风（无媒体）';
	const err = media.errors?.audio;
	if (err && !media.selfState.audioOn) return err.text;
	if (!canUseMedia.value) return '麦克风未接入';
	return media.selfState.audioOn ? '关闭麦克风' : '开启麦克风';
});

const videoLabel = computed(() => {
	if (stateOnly.value) return '摄像头（无媒体）';
	const err = media.errors?.video;
	if (err && !media.selfState.videoOn) return err.text;
	if (!canUseMedia.value) return '摄像头未接入';
	return media.selfState.videoOn ? '关闭摄像头' : '开启摄像头';
});

const screenLabel = computed(() => {
	if (stateOnly.value) return '屏幕共享（无媒体）';
	const err = media.errors?.screen;
	if (err && !media.selfState.screenOn) return err.text;
	if (!canUseMedia.value) return '屏幕共享未接入';
	return media.selfState.screenOn ? '停止共享' : '共享屏幕';
});

const hangupLabel = computed(() => {
	if (props.ending) return '正在结束…';
	if (isEnded.value) return '关闭';
	return '挂断';
});

let startSeq = 0;

async function startMedia() {
	const seq = ++startSeq;
	if (!props.open || props.minimized || stateOnly.value) return;
	let session = null;
	try {
		session = await acquireCallSession(props.call?.id || 0);
	} catch (error) {
		if (seq !== startSeq) return;
		if (Number(error?.status) === 503 && String(error?.code || '') === 'CALL_NOT_CONFIGURED') {
			mediaNotConfigured.value = true;
			await media.leave();
			return;
		}
		if (props.call?.id && !props.authToken) return;
	}
	if (seq !== startSeq || !props.open || props.minimized) return;
	await media.start({
		mediaControlToken: session?.mediaControlToken || '',
		authToken: session?.authToken || props.authToken,
		ownUserId: session?.ownUserId || 0,
		audio: true,
		video: props.call?.kind === 'video',
		kind: props.call?.kind || 'voice',
		name: session?.ownName || props.ownName,
		picture: props.ownAvatar,
		callId: props.call?.id || session?.call?.id || 0
	});
	void seq;
}

function retryStart() {
	void media.recoverConnection();
}

async function handleHangup() {
	if (props.ending || leaveBusy.value) return;
	leaveBusy.value = true;
	try {
		await media.leave();
	} catch {
		// best-effort media release before ending / leaving the call
	} finally {
		leaveBusy.value = false;
	}
	emit('hangup');
}

async function handleMinimize() {
	if (props.ending) return;
	// Minimising releases camera/mic/screen tracks and SDK listeners; restoring
	// re-joins with the same token.
	emit('minimize');
}

watch(
	() => [props.open, props.minimized, props.synthetic, props.authToken, props.call?.id, props.call?.kind],
	() => {
		if (!props.open || props.synthetic || props.minimized) {
			mediaNotConfigured.value = false;
			void media.leave();
			return;
		}
		void startMedia();
	},
	{ immediate: true }
);

watch(
	() => props.endError,
	(err) => {
		if (!err) return;
		if (props.minimized) {
			emit('minimize');
			return;
		}
		if (props.open && !stateOnly.value) {
			// Ending failed: re-join media so the user can keep talking or retry ending.
			void startMedia();
		}
	}
);

onBeforeUnmount(() => {
	void media.dispose();
});
</script>

<template>
	<Teleport to="body">
		<div
			v-if="open"
			class="call-overlay"
			:class="{ 'call-overlay--minimized': minimized }"
			role="dialog"
			aria-modal="true"
			:aria-label="callLabel"
		>
			<div class="call-overlay__backdrop"></div>
			<div class="call-overlay__inner">
				<div class="call-overlay__topbar">
					<button
						type="button"
						class="call-overlay__min"
						:disabled="ending"
						aria-label="最小化到后台"
						@click="handleMinimize"
					>
						最小化到后台
					</button>
					<span class="call-overlay__title">
						{{ callLabel }}
						<span v-if="stateOnly" class="call-overlay__mode-badge">仅通话状态（无媒体）</span>
					</span>
					<span class="call-overlay__count">
						{{ !stateOnly && canUseMedia && remoteCount > 0 ? `${remoteCount + 1} 人` : '' }}
					</span>
				</div>

				<div v-if="stateOnly" class="call-overlay__body call-overlay__body--stateonly">
					<p class="call-overlay__status" role="status">{{ statusText }}</p>
					<p class="call-overlay__hint">
						当前为「仅通话状态（无媒体）」模式：通话服务尚未配置，无法采集或播放音视频。通话状态、通知与挂断仍可正常使用。
					</p>
					<div class="call-overlay__hero">
						<UiAvatar
							:src="ownAvatar"
							:fallback="ownName"
							size="lg"
							class="call-overlay__avatar"
						/>
						<h2>{{ ownName }}</h2>
						<div class="call-overlay__micbar is-off">
							<span class="call-overlay__dot"></span>
							<template v-if="ending">正在结束通话…</template>
							<template v-else>无媒体（仅通话状态）</template>
						</div>
					</div>
				</div>

				<div v-else class="call-overlay__body">
					<p class="call-overlay__status" role="status" aria-live="polite">{{ statusText }}</p>

					<div v-if="media.phase === 'error' && media.joinError" class="call-inline-error" role="alert">
						<span>
							{{ media.joinError }}
							<small v-if="media.joinErrorDetail" class="call-inline-error__detail">{{ media.joinErrorDetail }}</small>
						</span>
						<button
							type="button"
							class="call-inline-btn call-inline-btn--primary"
							:disabled="media.busy.join || ending"
							@click="retryStart"
						>
							重试连接
						</button>
					</div>

					<div
						v-if="media.roomNotice && (media.roomNotice.retryable || media.roomNotice.kind === 'reconnecting' || media.roomNotice.kind === 'recovering')"
						class="call-inline-error call-inline-error--recovering"
						:class="{ 'call-inline-error--info': media.roomNotice.kind === 'reconnecting' }"
						:role="media.roomNotice.retryable ? 'alert' : 'status'"
					>
						<span>
							{{ media.roomNotice.text }}
							<small v-if="media.roomNotice.detail" class="call-inline-error__detail">{{ media.roomNotice.detail }}</small>
						</span>
						<button
							v-if="media.roomNotice.retryable"
							type="button"
							class="call-inline-btn call-inline-btn--primary"
							:disabled="media.busy.join || ending"
							@click="retryStart"
						>
							重试连接
						</button>
					</div>

					<div
						v-if="media.autoplayBlocked"
						class="call-inline-error call-inline-error--warn"
						role="alert"
					>
						<span>浏览器阻止了声音播放</span>
						<button
							type="button"
							class="call-inline-btn"
							:disabled="media.busy.audioResume"
							@click="media.resumeAudio()"
						>
							点击开启声音
						</button>
					</div>

					<CallMediaStage
						v-if="!minimized && !isEnded"
						:media="media"
						:own-name="ownName"
						:own-avatar="ownAvatar"
						class="call-overlay__stage"
					/>

					<div v-if="isEnded" class="call-overlay__ended" role="status">
						<p>{{ media.roomNotice?.text || '通话已结束' }}</p>
					</div>

					<div v-if="deviceErrors.length" class="call-overlay__device-errors" aria-live="polite">
						<div
							v-for="item in deviceErrors"
							:key="item.kind"
							class="call-inline-error call-inline-error--device"
							role="alert"
						>
							<span>{{ item.text }}</span>
							<button
								type="button"
								class="call-inline-btn"
								:disabled="(item.reason !== 'recovering' && !canUseMedia) || media.busy.join || media.busy[item.kind] || ending"
								:aria-label="`${item.reason === 'recovering' ? '重试连接' : '重试'}${item.text}`"
								@click="item.reason === 'recovering' ? retryStart() : media.retryDevice(item.kind)"
							>
								{{ item.reason === 'recovering' ? '重试连接' : '重试' }}
							</button>
						</div>
					</div>
				</div>

				<div v-if="endError && !ending" role="alert" class="call-overlay__end-error call-inline-error call-inline-error--danger">
					<span>结束通话失败：{{ endError }}</span>
					<button type="button" class="call-inline-btn" @click="handleHangup">重试结束通话</button>
				</div>

				<div class="call-overlay__controls">
					<button
						type="button"
						class="call-btn"
						:class="{ 'call-btn--off': !media.selfState.audioOn, 'call-btn--error': Boolean(media.errors.audio && !media.selfState.audioOn) }"
						:title="micLabel"
						:aria-label="micLabel"
						:aria-pressed="media.selfState.audioOn ? 'true' : 'false'"
						:disabled="!canUseMedia || ending || media.busy.audio || leaveBusy"
						@click="media.toggleAudio()"
					>
						<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3Zm-6 9a6 6 0 0 0 12 0M12 18v3" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8"/></svg>
						<span>{{ micLabel }}</span>
					</button>
					<button
						type="button"
						class="call-btn"
						:class="{ 'call-btn--off': !media.selfState.videoOn, 'call-btn--error': Boolean(media.errors.video && !media.selfState.videoOn) }"
						:title="videoLabel"
						:aria-label="videoLabel"
						:aria-pressed="media.selfState.videoOn ? 'true' : 'false'"
						:disabled="!canUseMedia || ending || media.busy.video || leaveBusy"
						@click="media.toggleVideo()"
					>
						<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="6" width="12.5" height="12" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="m15.5 10 5.5-3v10l-5.5-3" fill="none" stroke="currentColor" stroke-width="1.8"/></svg>
						<span>{{ videoLabel }}</span>
					</button>
					<button
						type="button"
						class="call-btn"
						:class="{ 'call-btn--on': media.selfState.screenOn, 'call-btn--off': !media.selfState.screenOn, 'call-btn--error': Boolean(media.errors.screen && !media.selfState.screenOn) }"
						:title="screenLabel"
						:aria-label="screenLabel"
						:aria-pressed="media.selfState.screenOn ? 'true' : 'false'"
						:disabled="!canUseMedia || ending || media.busy.screen || leaveBusy"
						@click="media.toggleScreen()"
					>
						<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="3" y="4.5" width="18" height="13" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M8.5 20.5h7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8"/></svg>
						<span>{{ screenLabel }}</span>
					</button>
					<button
						type="button"
						class="call-btn call-btn--hangup"
						:title="hangupLabel"
						:aria-label="hangupLabel"
						:disabled="ending || leaveBusy"
						:aria-busy="ending || leaveBusy ? 'true' : 'false'"
						@click="handleHangup"
					>
						<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 14c4.8-4.5 11.2-4.5 16 0l-1.8 3-3.5-1.2.2-2.3a9 9 0 0 0-5.8 0l.2 2.3L5.8 17 4 14Z" fill="currentColor"/></svg>
						<span>{{ hangupLabel }}</span>
					</button>
				</div>
				<button
					v-if="minimized"
					type="button"
					class="call-overlay__restore"
					@click="emit('minimize')"
				>
					恢复通话
				</button>
			</div>
		</div>
	</Teleport>
</template>
