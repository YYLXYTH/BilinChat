import { reactive } from 'vue';
import api from './api.js';
import {
	addAuthInvalidListener,
	clearStoredToken,
	getStoredToken,
	setRememberLogin,
	setStoredToken
} from './auth-storage.js';
import { clearLocalDataForUser } from './local-cache.js';

const DEFAULT_SITE_ICON_URL = '/logo.svg';
const DEFAULT_FEATURES = {
	apiVersion: 1,
	uploads: true,
	push: 'ntfy',
	pushAllowedHosts: ['ntfy.sh'],
	maxMessageLength: 4000,
	maxUploadBytes: 20 * 1024 * 1024,
	allowedFileTypes: '',
	retentionDays: 7,
	pushTopicMinLength: 16
};

const state = reactive({
	ready: false,
	token: getStoredToken(),
	session: null,
	site: {
		siteName: 'BilinChat',
		siteIconUrl: '',
		allowPublicRegister: false,
		bootstrapRequired: false,
		features: { ...DEFAULT_FEATURES }
	}
});

const LAST_USER_KEY = 'bilinchat.lastUserId';

function clearAuthState() {
	const userId = Number(state.session?.userId || 0);
	clearStoredToken();
	state.token = '';
	state.session = null;
	if (userId > 0) {
		try {
			void clearLocalDataForUser(userId).catch(() => {});
		} catch {
			// ignore cache cleanup failures
		}
	}
}

function applySiteMetadata(site) {
	const siteName = String(site?.siteName || 'BilinChat').trim() || 'BilinChat';
	const siteIconUrl = String(site?.siteIconUrl || '').trim();
	document.title = siteName;

	let favicon = document.querySelector('link[rel="icon"]');
	if (!favicon) {
		favicon = document.createElement('link');
		favicon.setAttribute('rel', 'icon');
		document.head.appendChild(favicon);
	}

	if (siteIconUrl) {
		favicon.setAttribute('href', siteIconUrl);
	} else {
		favicon.setAttribute('href', DEFAULT_SITE_ICON_URL);
	}
}

async function loadSite() {
	try {
		const payload = await api.getSite();
		setSite(payload.site);
	} catch {
		applySiteMetadata(state.site);
	}
}

async function initialize() {
	if (state.ready) {
		return;
	}

	await loadSite();

	if (!state.token) {
		state.ready = true;
		return;
	}

	try {
		const payload = await api.session();
		state.session = payload.session;
	} catch {
		clearAuthState();
	} finally {
		state.ready = true;
	}
}

async function login(credentials, remember = true) {
	const payload = await api.login(credentials);
	state.token = payload.token;
	state.session = payload.session;
	state.ready = true;
	setStoredToken(payload.token, remember);
	setRememberLogin(remember);
	const newUserId = Number(payload.session?.userId || 0);
	let lastUserId = 0;
	try {
		lastUserId = Number(localStorage.getItem(LAST_USER_KEY) || 0);
	} catch {
		lastUserId = 0;
	}
	if (Number.isFinite(lastUserId) && lastUserId > 0 && lastUserId !== newUserId) {
		await clearLocalDataForUser(lastUserId);
	}
	if (newUserId > 0) {
		try {
			localStorage.setItem(LAST_USER_KEY, String(newUserId));
		} catch {
			// ignore storage failures
		}
	}
}

async function logout() {
	try {
		if (state.token) {
			await api.logout();
		}
	} finally {
		clearAuthState();
	}
}

function setSession(session) {
	state.session = session;
}

function setSite(site) {
	const features = {
		...DEFAULT_FEATURES,
		...(state.site?.features || {}),
		...(site?.features || {})
	};
	const allowPublicRegister =
		site?.allowPublicRegister !== undefined
			? site.allowPublicRegister === true
			: state.site.allowPublicRegister === true;
	const bootstrapRequired =
		site?.bootstrapRequired !== undefined
			? site.bootstrapRequired === true
			: state.site.bootstrapRequired === true;
	state.site = {
		...state.site,
		...site,
		siteName: String(site?.siteName || 'BilinChat').trim() || 'BilinChat',
		siteIconUrl: String(site?.siteIconUrl || '').trim(),
		allowPublicRegister,
		bootstrapRequired,
		features
	};
	applySiteMetadata(state.site);
}

if (typeof window !== 'undefined') {
	addAuthInvalidListener(() => {
		clearAuthState();
	});
}

export default {
	get ready() {
		return state.ready;
	},
	get token() {
		return state.token;
	},
	get session() {
		return state.session;
	},
	get site() {
		return state.site;
	},
	get features() {
		return state.site.features;
	},
	initialize,
	login,
	logout,
	setSession,
	setSite,
	loadSite
};
