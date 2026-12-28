let audio = null;

function getAudio() {
	if (audio || typeof Audio === 'undefined') {
		return audio;
	}
	audio = new Audio('/new_message.mp3');
	audio.preload = 'auto';
	audio.volume = 0.5;
	return audio;
}

export function playMessageSound() {
	const player = getAudio();
	if (!player) {
		return;
	}
	try {
		player.currentTime = 0;
		player.play().catch(() => {});
	} catch {
		// ignore playback failures
	}
}
