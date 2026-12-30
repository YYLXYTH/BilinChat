<script setup>
import { computed, onMounted, reactive, ref } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import store from '../store.js';
import { getRememberLogin } from '../auth-storage.js';
import UiButton from '../components/ui/Button.vue';

const route = useRoute();
const router = useRouter();
const loading = ref(false);
const error = ref('');
const form = reactive({
  username: '',
  password: '',
  remember: getRememberLogin()
});
const registered = computed(() => route.query.registered === '1');
// Only allow same-origin absolute paths from ?redirect=; reject protocol
// relative ("//evil.com"), backslashes and login-page loops.
function safeRedirectTarget() {
  const raw = typeof route.query.redirect === 'string' ? route.query.redirect : '';
  if (!raw?.startsWith('/') || raw.startsWith('//') || raw.includes('\\')) {
    return '/';
  }
  if (raw === '/login' || raw.startsWith('/login?') || raw.startsWith('/login/')) {
    return '/';
  }
  return raw;
}
const siteIcon = computed(() => store.site.siteIconUrl || '/logo.svg');
const bootstrapRequired = computed(() => Boolean(store.site.bootstrapRequired));
const canPublicRegister = computed(
  () => bootstrapRequired.value || Boolean(store.site.allowPublicRegister)
);

onMounted(() => {
  // 刷新站点元数据，确保初始化完成或管理员修改注册开关后入口展示正确
  store.loadSite();
});

async function submit() {
  error.value = '';
  const username = form.username.trim();
  if (!username || !form.password) {
    error.value = '请输入用户名和密码';
    return;
  }

  loading.value = true;
  try {
    await store.login({ username, password: form.password }, form.remember);
    router.push(safeRedirectTarget());
  } catch (currentError) {
    error.value = currentError?.message || '登录失败，请稍后重试';
  } finally {
    loading.value = false;
  }
}
</script>

<template>
	<div class="login-page">
		<div class="auth-card">
			<div class="auth-brand">
				<img
					class="auth-logo"
					:src="siteIcon"
					:alt="`${store.site.siteName} 图标`"
					width="48"
					height="48"
				/>
				<h1 class="auth-title">{{ store.site.siteName }}</h1>
				<p class="auth-subtitle">登录后继续与团队协作，消息与进展一目了然。</p>
				<p v-if="bootstrapRequired" class="auth-subtitle">
					首次使用 BilinChat，请先创建管理员账号。
				</p>
			</div>

			<p v-if="registered" class="auth-banner" role="status">
				注册成功，现在可以使用新账号登录。
			</p>

			<form class="auth-form" novalidate @submit.prevent="submit">
				<label class="field">
					<span>用户名</span>
					<input
						v-model.trim="form.username"
						name="username"
						autocomplete="username"
						required
						:disabled="loading"
						placeholder="输入用户名"
					/>
				</label>
				<label class="field">
					<span>密码</span>
					<input
						v-model="form.password"
						name="password"
						type="password"
						autocomplete="current-password"
						required
						:disabled="loading"
						placeholder="输入密码"
					/>
				</label>

				<label class="auth-remember">
					<input v-model="form.remember" type="checkbox" :disabled="loading" />
					<span>保持我的登录状态</span>
				</label>

				<p v-if="error" class="error-text" role="alert">{{ error }}</p>

				<UiButton type="submit" block :disabled="loading">
					{{ loading ? '登录中…' : '登录' }}
				</UiButton>
				<UiButton
					v-if="canPublicRegister"
					variant="secondary"
					block
					@click="router.push('/register/public')"
				>
					{{ bootstrapRequired ? '创建管理员账号' : '注册账号' }}
				</UiButton>
			</form>

			<p class="auth-footer">BilinChat · 团队沟通</p>
		</div>
	</div>
</template>
