<script setup>
import { onBeforeUnmount, onMounted, ref, watch } from 'vue';

const props = defineProps({
	track: {
		type: Object,
		default: null
	},
	muted: {
		type: Boolean,
		default: true
	},
	label: {
		type: String,
		default: ''
	}
});

const videoEl = ref(null);
let stream = null;

function detach() {
	const el = videoEl.value;
	if (stream) {
		for (const item of stream.getTracks()) {
			try {
				stream.removeTrack(item);
			} catch {
				// ignore
			}
		}
		stream = null;
	}
	if (el) {
		try {
			el.srcObject = null;
		} catch {
			// ignore
		}
	}
}

function attach() {
	const el = videoEl.value;
	if (!el) return;
	detach();
	const track = props.track;
	if (!track) return;
	try {
		stream = new MediaStream([track]);
		el.srcObject = stream;
		const played = el.play?.();
		if (played && typeof played.catch === 'function') {
			played.catch(() => {
				// Autoplay of video tiles is muted; ignore and let the user gesture retry.
			});
		}
	} catch {
		stream = null;
	}
}

watch(() => props.track, attach, { flush: 'post' });
onMounted(attach);
onBeforeUnmount(detach);
</script>

<template>
	<!-- biome-ignore lint/a11y/useMediaCaption: live call video has no caption track -->
	<video
		ref="videoEl"
		class="media-video"
		:class="{ 'media-video--live': Boolean(track) }"
		:muted="muted"
		playsinline
		autoplay
		:aria-label="label || undefined"
	></video>
</template>
