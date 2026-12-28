import { createApp } from 'vue';
import App from './App.vue';
import router from './router.js';
import store from './store.js';
import { initTheme } from './theme.js';
import './styles/flat/base.css';
import './styles/flat/ui.css';
import './styles/flat/chat.css';
import './styles/flat/pages.css';
import './styles/flat/call.css';

initTheme();

// PWA：注册 Service Worker（通知点击聚焦 / 可安装到桌面与主屏幕）。
if (typeof navigator !== 'undefined' && 'serviceWorker' in navigator) {
	window.addEventListener('load', () => {
		navigator.serviceWorker.register('/sw.js').catch(() => {
			// 忽略不支持或被禁用的环境
		});
	});
}

store.initialize().finally(() => {
	const app = createApp(App);
	app.use(router);
	app.mount('#app');
});
