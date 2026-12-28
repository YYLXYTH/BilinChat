<script setup>
import { computed } from 'vue';
import MediaVideo from './MediaVideo.vue';

const props = defineProps({
	media: {
		type: Object,
		required: true
	},
	ownName: {
		type: String,
		default: ''
	},
	ownAvatar: {
		type: String,
		default: ''
	},
	compact: {
		type: Boolean,
		default: false
	}
});

const self = computed(() => props.media.selfState || {});
const remotes = computed(() => props.media.remotes || []);
const isConnecting = computed(
	() => props.media.phase === 'connecting' || props.media.phase === 'idle'
);

const screens = computed(() => {
	const list = [];
	if (self.value.screenOn && self.value.screenTrack) {
		list.push({
			key: 'self-screen',
			name: self.value.name || props.ownName || '我',
			own: true,
			track: self.value.screenTrack,
			audio: Boolean(self.value.screenAudioOn)
		});
	}
	for (const remote of remotes.value) {
		if (remote.screenOn && remote.screenTrack) {
			list.push({
				key: `remote-screen-${remote.id}`,
				name: remote.name || '参与者',
				own: false,
				track: remote.screenTrack,
				audio: Boolean(remote.screenAudioOn || remote.hasScreenAudioTrack)
			});
		}
	}
	return list;
});

const hasScreen = computed(() => screens.value.length > 0);

const people = computed(() => {
	const list = [
		{
			key: 'self',
			isSelf: true,
			name: self.value.name || props.ownName || '我',
			picture: self.value.picture || props.ownAvatar || '',
			isHost: false,
			audioOn: Boolean(self.value.audioOn),
			videoOn: Boolean(self.value.videoOn && self.value.videoTrack),
			videoTrack: self.value.videoTrack || null,
			screenOn: Boolean(self.value.screenOn)
		}
	];
	for (const remote of remotes.value) {
		list.push({
			key: remote.id,
			isSelf: false,
			name: remote.name || '参与者',
			picture: remote.picture || '',
			isHost: Boolean(remote.isHost),
			audioOn: Boolean(remote.audioOn),
			videoOn: Boolean(remote.videoOn && remote.videoTrack),
			videoTrack: remote.videoTrack || null,
			screenOn: Boolean(remote.screenOn)
		});
	}
	return list;
});

function initialOf(name) {
	const trimmed = String(name || '').trim();
	if (!trimmed) return '?';
	return Array.from(trimmed)[0].toUpperCase();
}
</script>

<template>
	<div
		class="call-stage"
		:class="{
			'call-stage--sharing': hasScreen,
			'call-stage--compact': compact,
			'call-stage--grid': !hasScreen && people.length > 1
		}"
	>
		<div v-if="isConnecting" class="call-stage__connecting" role="status" aria-live="polite">
			<span class="call-stage__spinner" aria-hidden="true"></span>
			<p>{{ media.waiting ? '等待主持人允许加入…' : '正在连接通话…' }}</p>
		</div>

		<template v-else>
			<div v-if="hasScreen" class="call-stage__screens" aria-label="屏幕共享画面">
				<figure v-for="screen in screens" :key="screen.key" class="call-screen">
					<MediaVideo
						:track="screen.track"
						:muted="true"
						:label="`${screen.name} 的屏幕共享`"
						class="call-screen__video"
					/>
					<figcaption class="call-screen__caption">
						<span class="call-screen__dot" aria-hidden="true"></span>
						<span>{{ screen.own ? '你正在共享屏幕' : `${screen.name} 正在共享屏幕` }}</span>
						<span v-if="screen.audio" class="call-screen__audio-tag">含共享音频</span>
					</figcaption>
				</figure>
			</div>

			<div
				class="call-stage__people"
				:class="{
					'call-stage__people--strip': hasScreen,
					'call-stage__people--solo': people.length === 1
				}"
				aria-label="通话成员画面"
			>
				<div
					v-for="tile in people"
					:key="tile.key"
					class="call-tile"
					:class="{
						'call-tile--self': tile.isSelf,
						'call-tile--off': !tile.videoOn,
						'call-tile--sharing': tile.screenOn
					}"
				>
					<MediaVideo
						v-if="tile.videoOn && tile.videoTrack"
						:track="tile.videoTrack"
						:muted="tile.isSelf"
						:label="`${tile.name} 的视频画面`"
						class="call-tile__video"
					/>
					<div v-else class="call-tile__avatar" aria-hidden="true">
						<img v-if="tile.picture" :src="tile.picture" alt="" />
						<span v-else>{{ initialOf(tile.name) }}</span>
					</div>
					<div class="call-tile__meta">
						<span class="call-tile__name">{{ tile.name }}{{ tile.isSelf ? '（我）' : '' }}</span>
						<span v-if="tile.isHost" class="call-tile__badge">主持人</span>
						<span v-if="tile.screenOn" class="call-tile__badge call-tile__badge--share">共享中</span>
						<span
							v-if="!tile.audioOn"
							class="call-tile__muted"
							title="麦克风未开启"
							aria-label="麦克风未开启"
						>
							静音
						</span>
					</div>
				</div>
			</div>
		</template>
	</div>
</template>
