<script setup>
import { computed, onMounted, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import api from '../api.js';
import store from '../store.js';
import UiButton from '../components/ui/Button.vue';

const route = useRoute();
const router = useRouter();
const submitting = ref(false);
const validating = ref(false);
const error = ref('');
const inviteError = ref('');
const invite = ref(null);

const form = reactive({
  username: '',
  displayName: '',
  password: '',
  confirmPassword: ''
});

const token = computed(() => String(route.params.token || '').trim());
const isPublicRegister = computed(() => token.value === 'public');
const siteIcon = computed(() => store.site.siteIconUrl || '/logo.svg');
const bootstrapRequired = computed(() => Boolean(store.site.bootstrapRequired));
const publicRegisterClosed = computed(
  () =>
    isPublicRegister.value &&
    !bootstrapRequired.value &&
    !store.site.allowPublicRegister
);
const showForm = computed(() => {
  if (isPublicRegister.value) {
    return !publicRegisterClosed.value;
  }
  return Boolean(invite.value) && !validating.value && !inviteError.value;
});
const authKicker = computed(() => {
  if (!isPublicRegister.value) {
    return '邀请注册';
  }
  return bootstrapRequired.value ? '初始化站点' : '公开注册';
});
const authSubtitle = computed(() => {
  if (!isPublicRegister.value) {
    return '通过管理员生成的一次性注册链接创建自己的账号。';
  }
  if (bootstrapRequired.value) {
    return '创建第一个账号，它将自动成为站点管理员。';
  }
  return '创建自己的账号，加入团队协作。';
});
const submitLabel = computed(() => {
  if (submitting.value) {
    return '注册中…';
  }
  return isPublicRegister.value && bootstrapRequired.value ? '创建管理员账号' : '完成注册';
});

function syncPublicRegisterState() {
  if (!isPublicRegister.value) {
    return;
  }
  validating.value = false;
  inviteError.value = publicRegisterClosed.value
    ? '公开注册未开放，请向管理员获取邀请链接'
    : '';
}

watch(publicRegisterClosed, syncPublicRegisterState);

async function loadInvite() {
  if (isPublicRegister.value) {
    syncPublicRegisterState();
    return;
  }

  if (!token.value) {
    inviteError.value = '注册链接无效，请向管理员获取新的邀请链接';
    return;
  }

  validating.value = true;
  inviteError.value = '';
  try {
    const payload = await api.getRegisterInvite(token.value);
    invite.value = payload.invite;
    if (payload.site) {
      store.setSite(payload.site);
    }
  } catch (currentError) {
    invite.value = null;
    inviteError.value = currentError?.message || '注册链接无效或已失效';
  } finally {
    validating.value = false;
  }
}

async function submit() {
  error.value = '';
  const username = form.username.trim();
  const displayName = form.displayName.trim();
  if (!username) {
    error.value = '请输入用户名';
    return;
  }
  if (!displayName) {
    error.value = '请输入显示名称';
    return;
  }
  if (!form.password) {
    error.value = '请输入密码';
    return;
  }
  if (!form.confirmPassword) {
    error.value = '请再次输入密码以确认';
    return;
  }
  if (form.password !== form.confirmPassword) {
    error.value = '两次输入的密码不一致';
    return;
  }

  submitting.value = true;
  try {
    const payload = { username, displayName, password: form.password };
    if (isPublicRegister.value) {
      await api.register(payload);
    } else {
      await api.registerWithInvite(token.value, payload);
    }
    router.push({ name: 'login', query: { registered: '1' } });
  } catch (currentError) {
    error.value = currentError?.message || '注册失败，请稍后重试';
  } finally {
    submitting.value = false;
  }
}

onMounted(loadInvite);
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
				<span class="auth-kicker">{{ authKicker }}</span>
				<h1 class="auth-title">{{ store.site.siteName }}</h1>
				<p class="auth-subtitle">{{ authSubtitle }}</p>
			</div>

			<p v-if="validating" class="auth-state" role="status">
				<span class="auth-spinner" aria-hidden="true"></span>
				正在验证注册链接…
			</p>

			<div v-else-if="inviteError" class="auth-state auth-state--error" role="alert">
				<p>{{ inviteError }}</p>
			</div>

			<p v-if="invite?.note" class="auth-invite-note">
				<span>邀请说明</span>
				<strong>{{ invite.note }}</strong>
			</p>

			<form v-if="showForm" class="auth-form" novalidate @submit.prevent="submit">
				<label class="field">
					<span>用户名</span>
					<input
						v-model.trim="form.username"
						name="username"
						autocomplete="username"
						required
						:disabled="submitting"
						placeholder="登录用户名"
					/>
				</label>
				<label class="field">
					<span>显示名称</span>
					<input
						v-model.trim="form.displayName"
						name="nickname"
						autocomplete="nickname"
						required
						:disabled="submitting"
						placeholder="聊天中显示的名称"
					/>
				</label>
				<label class="field">
					<span>密码</span>
					<input
						v-model="form.password"
						name="new-password"
						type="password"
						autocomplete="new-password"
						required
						minlength="6"
						maxlength="128"
						:disabled="submitting"
						placeholder="设置登录密码（6-128 位）"
					/>
				</label>
				<label class="field">
					<span>确认密码</span>
					<input
						v-model="form.confirmPassword"
						name="confirm-password"
						type="password"
						autocomplete="new-password"
						required
						:disabled="submitting"
						placeholder="再次输入密码"
					/>
				</label>

				<p v-if="error" class="error-text" role="alert">{{ error }}</p>

				<UiButton type="submit" block :disabled="submitting">
					{{ submitLabel }}
				</UiButton>
			</form>

			<p class="auth-back">
				<router-link :to="{ name: 'login' }">已有账号？返回登录</router-link>
			</p>

			<p class="auth-footer">BilinChat · 团队沟通</p>
		</div>
	</div>
</template>
