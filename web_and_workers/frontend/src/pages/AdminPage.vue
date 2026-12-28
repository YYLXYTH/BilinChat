<script setup>
import { computed } from 'vue';
import { RouterView, useRoute, useRouter } from 'vue-router';
import store from '../store.js';
import UiButton from '../components/ui/Button.vue';

const route = useRoute();
const router = useRouter();
const siteIcon = computed(() => store.site.siteIconUrl || '/logo.svg');

const navItems = [
  {
    label: '用户管理',
    description: '创建、禁用、删除和重置用户',
    to: '/admin/users'
  },
  {
    label: '消息查看',
    description: '搜索消息并查看群组、私信会话',
    to: '/admin/messages'
  },
  {
    label: '系统设置',
    description: '管理站点配置、消息与清理、上传限制和推送服务',
    to: '/admin/site'
  }
];

function isActive(item) {
  return route.path.startsWith(item.to);
}
</script>

<template>
	<div class="admin-page">
		<div class="admin-layout">
			<aside class="admin-sidebar">
				<div class="admin-brand">
					<img
						class="admin-brand__logo"
						:src="siteIcon"
						:alt="`${store.site.siteName} 图标`"
						width="32"
						height="32"
					/>
					<div class="admin-brand__text">
						<strong class="admin-brand__name">{{ store.site.siteName }}</strong>
						<span class="admin-brand__sub">管理后台</span>
					</div>
				</div>

				<nav class="admin-nav" aria-label="后台功能">
					<button
						v-for="item in navItems"
						:key="item.to"
						type="button"
						class="admin-nav-item"
						:class="{ 'admin-nav-item--active': isActive(item) }"
						:aria-current="isActive(item) ? 'page' : undefined"
						@click="router.push(item.to)"
					>
						<strong class="admin-nav-item__label">{{ item.label }}</strong>
						<span class="admin-nav-item__desc">{{ item.description }}</span>
					</button>
				</nav>

				<div class="admin-sidebar__footer">
					<UiButton variant="secondary" size="sm" block @click="router.push('/')">
						返回聊天
					</UiButton>
					<UiButton variant="ghost" size="sm" block @click="router.push('/settings')">
						个人设置
					</UiButton>
				</div>
			</aside>

			<main class="admin-main">
				<RouterView />
			</main>
		</div>
	</div>
</template>
