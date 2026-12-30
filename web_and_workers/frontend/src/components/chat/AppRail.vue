<script setup>
import { computed, onBeforeUnmount, onMounted, ref } from 'vue';
import UiAvatar from '../ui/Avatar.vue';

const props = defineProps({
  siteName: {
    type: String,
    default: 'BilinChat'
  },
  siteIconUrl: {
    type: String,
    default: ''
  },
  isAdmin: {
    type: Boolean,
    default: false
  },
  unreadTotal: {
    type: Number,
    default: 0
  },
  themeResolved: {
    type: String,
    default: 'light'
  },
  session: {
    type: Object,
    default: null
  }
});

const emit = defineEmits(['admin', 'settings', 'logout', 'toggle-theme']);

const menuOpen = ref(false);
const menuRootEl = ref(null);
const displayName = computed(() => props.session?.displayName || props.session?.username || '我');

function closeMenu() {
  menuOpen.value = false;
}

function toggleMenu() {
  menuOpen.value = !menuOpen.value;
}

function runAction(action) {
  closeMenu();
  emit(action);
}

function handlePointerDown(event) {
  if (menuRootEl.value && !menuRootEl.value.contains(event.target)) {
    closeMenu();
  }
}

function handleKeydown(event) {
  if (event.key === 'Escape') {
    closeMenu();
  }
}

onMounted(() => {
  window.addEventListener('pointerdown', handlePointerDown);
  window.addEventListener('keydown', handleKeydown);
});
onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handlePointerDown);
  window.removeEventListener('keydown', handleKeydown);
});
</script>

<template>
  <aside class="app-rail" aria-label="主导航">
    <div class="app-rail__brand" :title="siteName">
      <img :src="siteIconUrl || '/logo.svg'" alt="" />
    </div>

    <nav class="app-rail__nav" aria-label="功能导航">
      <button
        type="button"
        class="app-rail__btn app-rail__btn--active"
        aria-label="聊天"
        aria-current="page"
        title="聊天"
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <path
            d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H12l-4.2 3.2a.6.6 0 0 1-1-.5V17H6.5A2.5 2.5 0 0 1 4 14.5v-8Z"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
          <path
            d="M8.5 9h7M8.5 12.2h4.5"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-width="1.8"
          />
        </svg>
        <span v-if="unreadTotal > 0" class="app-rail__badge" aria-hidden="true"></span>
      </button>

      <button
        v-if="isAdmin"
        type="button"
        class="app-rail__btn"
        aria-label="管理后台"
        title="管理后台"
        @click="emit('admin')"
      >
        <svg viewBox="0 0 24 24" aria-hidden="true">
          <path
            d="M12 3.5 19 6v5.4c0 4.1-2.8 7.3-7 9.1-4.2-1.8-7-5-7-9.1V6l7-2.5Z"
            fill="none"
            stroke="currentColor"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
          <path
            d="m9 12 2.1 2.1L15.2 10"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
        </svg>
      </button>
    </nav>

    <div class="app-rail__spacer"></div>

    <nav class="app-rail__nav" aria-label="偏好与账户">
      <button
        type="button"
        class="app-rail__btn"
        :aria-label="themeResolved === 'dark' ? '切换到浅色主题' : '切换到深色主题'"
        :title="themeResolved === 'dark' ? '切换到浅色主题' : '切换到深色主题'"
        @click="emit('toggle-theme')"
      >
        <svg v-if="themeResolved === 'dark'" viewBox="0 0 24 24" aria-hidden="true">
          <circle cx="12" cy="12" r="4" fill="none" stroke="currentColor" stroke-width="1.8" />
          <path
            d="M12 2.8v2.2M12 19v2.2M4.6 4.6 6.2 6.2M17.8 17.8l1.6 1.6M2.8 12H5M19 12h2.2M4.6 19.4l1.6-1.6M17.8 6.2l1.6-1.6"
            fill="none"
            stroke="currentColor"
            stroke-linecap="round"
            stroke-width="1.8"
          />
        </svg>
        <svg v-else viewBox="0 0 24 24" aria-hidden="true">
          <path
            d="M20 14.2A8 8 0 0 1 9.8 4 8 8 0 1 0 20 14.2Z"
            fill="none"
            stroke="currentColor"
            stroke-linejoin="round"
            stroke-width="1.8"
          />
        </svg>
      </button>

      <div ref="menuRootEl" class="app-rail__menu-wrap">
        <button
          type="button"
          class="app-rail__avatar-btn"
          aria-label="打开账户菜单"
          :aria-expanded="menuOpen ? 'true' : 'false'"
          title="账户菜单"
          @click="toggleMenu"
        >
          <UiAvatar :src="session?.avatarUrl" :fallback="displayName" size="sm" />
        </button>
        <Transition name="chat-fade">
          <div v-if="menuOpen" class="app-rail__menu" role="menu">
            <div class="app-rail__menu-user">
              <strong>{{ displayName }}</strong>
              <span v-if="session?.username">@{{ session.username }}</span>
            </div>
            <button type="button" class="app-rail__menu-item" role="menuitem" @click="runAction('settings')">
              个人设置
            </button>
            <button type="button" class="app-rail__menu-item" role="menuitem" @click="runAction('toggle-theme')">
              {{ themeResolved === 'dark' ? '切换浅色主题' : '切换深色主题' }}
            </button>
            <button
              v-if="isAdmin"
              type="button"
              class="app-rail__menu-item"
              role="menuitem"
              @click="runAction('admin')"
            >
              管理后台
            </button>
            <button
              type="button"
              class="app-rail__menu-item app-rail__menu-item--danger"
              role="menuitem"
              @click="runAction('logout')"
            >
              退出登录
            </button>
          </div>
        </Transition>
      </div>
    </nav>
  </aside>
</template>
