import { computed, ref } from 'vue';

export function useChatViewport({ activeRoom }) {
	const width = ref(typeof window !== 'undefined' ? window.innerWidth : 1280);
	const mobileView = ref('list');
	const showMemberPanel = ref(width.value >= 1280);
	let viewportInitialized = false;

	const isMobile = computed(() => width.value < 768);
	const isCompact = computed(() => width.value < 1024);
	// The right side panel is docked only on wide desktops; below 1280px it
	// behaves as an overlay drawer (see chat.css) and the AppRail is hidden.
	const isDesktop = computed(() => width.value >= 1280);

	function syncViewportState() {
		if (typeof window === 'undefined') {
			return;
		}
		const wasMobile = isMobile.value;
		const wasDesktop = isDesktop.value;
		width.value = window.innerWidth;
		if (!viewportInitialized) {
			showMemberPanel.value = width.value >= 1280;
			viewportInitialized = true;
		}
		if (isMobile.value) {
			if (!activeRoom.value) {
				mobileView.value = 'list';
			} else if (mobileView.value !== 'chat' && mobileView.value !== 'list') {
				mobileView.value = 'chat';
			}
			if (!wasMobile) {
				showMemberPanel.value = false;
			}
		} else {
			mobileView.value = 'chat';
			if (wasDesktop && !isDesktop.value) {
				showMemberPanel.value = false;
			}
		}
	}

	function openConversationView() {
		if (isMobile.value) {
			mobileView.value = 'chat';
		}
	}

	function returnToConversationList() {
		if (isMobile.value) {
			mobileView.value = 'list';
		}
		showMemberPanel.value = false;
	}

	function toggleMemberPanel() {
		showMemberPanel.value = !showMemberPanel.value;
	}

	function closeMemberPanel() {
		showMemberPanel.value = false;
	}

	return {
		width,
		isMobile,
		isCompact,
		isDesktop,
		mobileView,
		showMemberPanel,
		syncViewportState,
		openConversationView,
		returnToConversationList,
		toggleMemberPanel,
		closeMemberPanel
	};
}
