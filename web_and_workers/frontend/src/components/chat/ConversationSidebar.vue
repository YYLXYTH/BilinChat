<script setup>
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import api from '../../api.js';
import ConversationItem from './ConversationItem.vue';
import UiAvatar from '../ui/Avatar.vue';
import UiButton from '../ui/Button.vue';
import UiSelect from '../ui/Select.vue';

const props = defineProps({
  session: {
    type: Object,
    default: null
  },
  conversationItems: {
    type: Array,
    default: () => []
  },
  activeRoomKey: {
    type: String,
    default: ''
  },
  sidebarLoading: {
    type: Boolean,
    default: false
  },
  users: {
    type: Array,
    default: () => []
  },
  usersWithoutDm: {
    type: Array,
    default: () => []
  },
  showQuickActions: {
    type: Boolean,
    default: false
  },
  quickActionMode: {
    type: String,
    default: ''
  },
  groupSubmitting: {
    type: Boolean,
    default: false
  },
  createGroupForm: {
    type: Object,
    required: true
  },
  groupVisibilityOptions: {
    type: Array,
    default: () => []
  },
  showFooter: {
    type: Boolean,
    default: false
  },
  formatListTime: {
    type: Function,
    default: () => ''
  },
  isRoomMuted: {
    type: Function,
    default: () => false
  },
  isAdmin: {
    type: Boolean,
    default: false
  },
  createGroupAction: {
    type: Function,
    default: null
  }
});

const emit = defineEmits([
  'toggle-quick-actions',
  'set-quick-mode',
  'create-group',
  'open-conversation',
  'open-dm',
  'jump-to-message',
  'open-settings',
  'open-admin',
  'logout'
]);

const query = ref('');
const searchFocused = ref(false);
const searchRootEl = ref(null);
const plusMenuOpen = ref(false);
const activeModal = ref('');
const dmPickerQuery = ref('');
const recentSearches = ref([]);
const messageResults = ref([]);
const searchingMessages = ref(false);

let searchTimer = null;
let searchRequestSeq = 0;

const recentStorageKey = computed(() => {
  const id = Number(props.session?.userId || 0);
  return `bilinchat.recentSearches.${id || 'guest'}`;
});

const normalizedQuery = computed(() => query.value.trim().toLowerCase());
const dropdownVisible = computed(() => searchFocused.value);

const filteredItems = computed(() => {
  const keyword = normalizedQuery.value;
  if (!keyword) {
    return props.conversationItems;
  }
  return props.conversationItems.filter((item) => {
    const haystack = `${item.title || ''} ${item.originalTitle || ''} ${item.subtitle || ''} ${item.preview || ''}`.toLowerCase();
    return haystack.includes(keyword);
  });
});

const filteredDmUsers = computed(() => {
  const keyword = dmPickerQuery.value.trim().toLowerCase();
  if (!keyword) {
    return props.usersWithoutDm;
  }
  return props.usersWithoutDm.filter((user) =>
    `${user.displayName || ''} ${user.username || ''}`.toLowerCase().includes(keyword)
  );
});

const displayName = computed(
  () => props.session?.displayName || props.session?.username || '我'
);
const roleLabel = computed(() => (props.session?.isAdmin ? '管理员账号' : '团队成员'));

function loadRecentSearches() {
  try {
    const parsed = JSON.parse(localStorage.getItem(recentStorageKey.value) || '[]');
    recentSearches.value = Array.isArray(parsed)
      ? parsed.filter((item) => typeof item === 'string' && item.trim()).slice(0, 8)
      : [];
  } catch {
    recentSearches.value = [];
  }
}

function saveRecentSearches() {
  try {
    localStorage.setItem(recentStorageKey.value, JSON.stringify(recentSearches.value));
  } catch {
    // ignore storage errors
  }
}

function pushRecentSearch(keyword) {
  const clean = String(keyword || '').trim();
  if (!clean) {
    return;
  }
  recentSearches.value = [clean, ...recentSearches.value.filter((item) => item !== clean)].slice(0, 8);
  saveRecentSearches();
}

function clearRecentSearches() {
  recentSearches.value = [];
  saveRecentSearches();
}

function removeRecentSearch(keyword) {
  recentSearches.value = recentSearches.value.filter((item) => item !== keyword);
  saveRecentSearches();
}

function runRecentSearch(keyword) {
  query.value = keyword;
  scheduleMessageSearch();
}

function clearQuery() {
  query.value = '';
  messageResults.value = [];
  searchFocused.value = true;
}

async function runMessageSearch() {
  const keyword = query.value.trim();
  if (!keyword) {
    messageResults.value = [];
    searchingMessages.value = false;
    return;
  }
  const seq = ++searchRequestSeq;
  searchingMessages.value = true;
  try {
    const payload = await api.searchUserMessages({ keyword, limit: 20 });
    if (seq !== searchRequestSeq) {
      return;
    }
    messageResults.value = Array.isArray(payload?.messages) ? payload.messages : [];
  } catch {
    if (seq === searchRequestSeq) {
      messageResults.value = [];
    }
  } finally {
    if (seq === searchRequestSeq) {
      searchingMessages.value = false;
    }
  }
}

function scheduleMessageSearch() {
  if (searchTimer) {
    clearTimeout(searchTimer);
    searchTimer = null;
  }
  const keyword = query.value.trim();
  if (!keyword) {
    messageResults.value = [];
    searchingMessages.value = false;
    return;
  }
  searchTimer = setTimeout(runMessageSearch, 260);
}

function handleSearchEnter() {
  pushRecentSearch(query.value);
  void runMessageSearch();
}

function selectConversation(item) {
  pushRecentSearch(query.value);
  searchFocused.value = false;
  emit('open-conversation', item);
}

function selectMessageResult(result) {
  pushRecentSearch(query.value);
  searchFocused.value = false;
  emit('jump-to-message', {
    room: result.room,
    messageId: Number(result.id)
  });
}

function openModal(mode) {
  plusMenuOpen.value = false;
  activeModal.value = mode;
  dmPickerQuery.value = '';
  emit('set-quick-mode', mode);
}

function closeModal() {
  activeModal.value = '';
  if (props.quickActionMode) {
    emit('set-quick-mode', props.quickActionMode);
  }
}

async function submitGroup() {
  if (props.createGroupAction) {
    const ok = await props.createGroupAction();
    if (ok) {
      activeModal.value = '';
    }
    return;
  }
  emit('create-group');
}

function chooseDmUser(user) {
  activeModal.value = '';
  emit('open-dm', user);
}

function formatSnippet(text) {
  const clean = String(text || '').replace(/\s+/g, ' ').trim();
  return clean.length > 60 ? `${clean.slice(0, 60)}…` : clean;
}

function handleOutsidePointer(event) {
  if (searchRootEl.value && !searchRootEl.value.contains(event.target)) {
    searchFocused.value = false;
  }
  if (plusMenuOpen.value) {
    plusMenuOpen.value = false;
  }
}

function handleKeydown(event) {
  if (event.key === 'Escape') {
    searchFocused.value = false;
    plusMenuOpen.value = false;
    if (activeModal.value) {
      closeModal();
    }
  }
}

watch(
  () => props.session?.userId,
  () => loadRecentSearches(),
  { immediate: true }
);
watch(query, scheduleMessageSearch);
watch(
  () => props.quickActionMode,
  (mode) => {
    if (mode === 'group' || mode === 'dm') {
      activeModal.value = mode;
    } else {
      activeModal.value = '';
    }
  }
);

onMounted(() => {
  window.addEventListener('pointerdown', handleOutsidePointer);
  window.addEventListener('keydown', handleKeydown);
});
onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handleOutsidePointer);
  window.removeEventListener('keydown', handleKeydown);
  if (searchTimer) {
    clearTimeout(searchTimer);
  }
});
</script>

<template>
  <aside class="chat-sidebar" aria-label="会话列表">
    <header class="chat-sidebar__header chat-sidebar__header--slim">
      <button
        type="button"
        class="chat-sidebar__me"
        title="个人设置"
        @click="emit('open-settings')"
      >
        <UiAvatar :src="session?.avatarUrl" :fallback="displayName" size="sm" />
        <span class="chat-sidebar__me-text">
          <strong>{{ displayName }}</strong>
          <span>{{ roleLabel }}</span>
        </span>
      </button>
    </header>

    <div class="chat-sidebar__search-row">
      <div ref="searchRootEl" class="chat-sidebar__search-box">
        <div class="chat-sidebar__search">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <circle cx="11" cy="11" r="6.5" fill="none" stroke="currentColor" stroke-width="1.8" />
            <path
              d="m16 16 4 4"
              fill="none"
              stroke="currentColor"
              stroke-linecap="round"
              stroke-width="1.8"
            />
          </svg>
          <input
            v-model="query"
            type="text"
            inputmode="search"
            enterkeyhint="search"
            autocomplete="off"
            aria-label="搜索会话或聊天内容"
            placeholder="搜索"
            @focus="searchFocused = true"
            @keydown.enter="handleSearchEnter"
          />
          <button
            v-if="query"
            type="button"
            class="chat-sidebar__search-clear"
            aria-label="清除搜索"
            @click="clearQuery"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path
                d="m6 6 12 12M18 6 6 18"
                fill="none"
                stroke="currentColor"
                stroke-linecap="round"
                stroke-width="2"
              />
            </svg>
          </button>
        </div>

        <Transition name="chat-fade">
          <div v-if="dropdownVisible" class="chat-search-dropdown">
            <template v-if="!query.trim()">
              <div v-if="recentSearches.length" class="chat-search-dropdown__section">
                <div class="chat-search-dropdown__head">
                  <span>最近搜索</span>
                  <button
                    type="button"
                    class="chat-search-dropdown__icon-btn"
                    aria-label="清空最近搜索"
                    title="清空最近搜索"
                    @click="clearRecentSearches"
                  >
                    <svg viewBox="0 0 24 24" aria-hidden="true">
                      <path
                        d="M4 7h16M9.5 7V4.5h5V7M6.5 7l.8 12h9.4l.8-12M10 11v4.5M14 11v4.5"
                        fill="none"
                        stroke="currentColor"
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        stroke-width="1.7"
                      />
                    </svg>
                  </button>
                </div>
                <div class="chat-search-dropdown__recent-list">
                  <div v-for="keyword in recentSearches" :key="keyword" class="chat-recent-chip">
                    <button type="button" class="chat-recent-chip__label" @click="runRecentSearch(keyword)">
                      {{ keyword }}
                    </button>
                    <button
                      type="button"
                      class="chat-recent-chip__remove"
                      :aria-label="`删除搜索记录 ${keyword}`"
                      @click="removeRecentSearch(keyword)"
                    >
                      <svg viewBox="0 0 24 24" aria-hidden="true">
                        <path d="m7 7 10 10M17 7 7 17" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" />
                      </svg>
                    </button>
                  </div>
                </div>
              </div>

              <div class="chat-search-dropdown__section">
                <div class="chat-search-dropdown__head">
                  <span>会话列表（{{ conversationItems.length }}）</span>
                </div>
                <p class="chat-search-dropdown__hint">输入关键词可搜索会话名称、成员或聊天消息内容。</p>
              </div>
            </template>

            <template v-else>
              <div class="chat-search-dropdown__section">
                <div class="chat-search-dropdown__head">
                  <span>匹配会话</span>
                  <span class="chat-search-dropdown__count">{{ filteredItems.length }}</span>
                </div>
                <div v-if="filteredItems.length" class="chat-search-dropdown__list">
                  <button
                    v-for="item in filteredItems.slice(0, 6)"
                    :key="`match-${item.key}`"
                    type="button"
                    class="chat-search-result"
                    @click="selectConversation(item)"
                  >
                    <UiAvatar :src="item.avatarUrl" :fallback="item.fallback" size="sm" />
                    <span class="chat-search-result__body">
                      <strong>{{ item.title }}</strong>
                      <small>{{ item.originalTitle !== item.title ? item.originalTitle : item.subtitle }}</small>
                    </span>
                  </button>
                </div>
                <p v-else class="chat-search-dropdown__hint">没有匹配的会话名称。</p>
              </div>

              <div class="chat-search-dropdown__section">
                <div class="chat-search-dropdown__head">
                  <span>聊天记录</span>
                  <span v-if="searchingMessages" class="chat-search-dropdown__count">搜索中…</span>
                  <span v-else class="chat-search-dropdown__count">{{ messageResults.length }}</span>
                </div>
                <div v-if="messageResults.length" class="chat-search-dropdown__list">
                  <button
                    v-for="result in messageResults"
                    :key="`msg-${result.id}`"
                    type="button"
                    class="chat-search-result"
                    @click="selectMessageResult(result)"
                  >
                    <UiAvatar :src="result.sender?.avatarUrl" :fallback="result.sender?.displayName" size="sm" />
                    <span class="chat-search-result__body">
                      <strong>{{ formatSnippet(result.content || result.attachment?.name || '图片附件') }}</strong>
                      <small>
                        {{ result.sender?.displayName }} · {{ result.room?.kind === 'dm' ? `私信 ${result.room?.name || ''}` : result.room?.name }}
                      </small>
                    </span>
                    <time>{{ formatListTime(result.createdAt) }}</time>
                  </button>
                </div>
                <p v-else class="chat-search-dropdown__hint">
                  {{ searchingMessages ? '正在搜索聊天消息…' : '未找到包含该关键词的聊天记录。' }}
                </p>
              </div>
            </template>
          </div>
        </Transition>
      </div>

      <div class="chat-sidebar__plus-wrap">
        <button
          type="button"
          class="chat-sidebar__plus"
          :class="{ 'chat-sidebar__plus--open': plusMenuOpen }"
          aria-label="新建会话"
          aria-haspopup="menu"
          :aria-expanded="plusMenuOpen ? 'true' : 'false'"
          title="新建群组或发起私信"
          @click.stop="plusMenuOpen = !plusMenuOpen"
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              d="M12 5v14M5 12h14"
              fill="none"
              stroke="currentColor"
              stroke-linecap="round"
              stroke-width="2"
            />
          </svg>
        </button>
        <Transition name="chat-fade">
          <div v-if="plusMenuOpen" class="chat-plus-menu" role="menu" @click.stop>
            <button type="button" class="chat-plus-menu__item" role="menuitem" @click="openModal('group')">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <circle cx="9" cy="8.5" r="3" fill="none" stroke="currentColor" stroke-width="1.7" />
                <path d="M3.5 19c.5-3 2.8-4.5 5.5-4.5s5 1.5 5.5 4.5M18 8v6M15 11h6" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
              </svg>
              <span>创建群组</span>
            </button>
            <button type="button" class="chat-plus-menu__item" role="menuitem" @click="openModal('dm')">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H12l-4 3v-3H6.5A2.5 2.5 0 0 1 4 14.5v-8Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                <path d="M12 8v5M9.5 10.5h5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
              </svg>
              <span>发起私信</span>
            </button>
          </div>
        </Transition>
      </div>
    </div>

    <div class="chat-sidebar__list" aria-label="会话">
      <div
        v-if="sidebarLoading && !conversationItems.length"
        class="chat-sidebar__loading chat-sidebar__loading--skeleton"
        aria-label="正在同步会话列表"
      >
        <div v-for="index in 4" :key="index" class="chat-skel" aria-hidden="true">
          <span class="chat-skel__avatar"></span>
          <span class="chat-skel__lines">
            <span class="chat-skel__line chat-skel__line--title"></span>
            <span class="chat-skel__line chat-skel__line--preview"></span>
          </span>
        </div>
      </div>

      <template v-else-if="filteredItems.length">
        <ConversationItem
          v-for="item in filteredItems"
          :key="item.key"
          :item="item"
          :active="activeRoomKey === item.key"
          :muted="isRoomMuted(item.key)"
          :time-text="formatListTime(item.lastMessageAt)"
          @select="emit('open-conversation', item)"
        />
      </template>

      <div v-else-if="normalizedQuery" class="chat-sidebar__empty">
        <p>没有找到匹配「{{ query.trim() }}」的会话。</p>
      </div>

      <div v-else class="chat-sidebar__empty">
        <span class="chat-sidebar__empty-icon" aria-hidden="true">
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path
              d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H12l-4.2 3.2a.6.6 0 0 1-1-.5V17H6.5A2.5 2.5 0 0 1 4 14.5v-8Z"
              fill="none"
              stroke="currentColor"
              stroke-linejoin="round"
              stroke-width="1.8"
            />
          </svg>
        </span>
        <strong>还没有会话</strong>
        <p>点击右上角的 + 创建群组或发起私信。</p>
      </div>
    </div>

    <footer v-if="showFooter" class="chat-sidebar__footer">
      <UiButton variant="ghost" size="sm" @click="emit('open-settings')">设置</UiButton>
      <UiButton v-if="isAdmin" variant="ghost" size="sm" @click="emit('open-admin')">后台</UiButton>
      <UiButton variant="ghost" size="sm" @click="emit('logout')">退出</UiButton>
    </footer>
  </aside>

  <Teleport to="body">
    <Transition name="chat-fade">
      <div v-if="activeModal" class="modal-backdrop" role="presentation" @mousedown.self="closeModal">
        <section class="modal-panel modal-panel--wide" role="dialog" aria-modal="true">
          <header class="modal-panel__header">
            <strong>{{ activeModal === 'group' ? '创建群组' : '发起私信' }}</strong>
            <UiButton variant="ghost" size="icon" aria-label="关闭弹窗" title="关闭" @click="closeModal">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="m6 6 12 12M18 6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.9" />
              </svg>
            </UiButton>
          </header>

          <form v-if="activeModal === 'group'" class="modal-panel__body" @submit.prevent="submitGroup">
            <label class="field">
              <span>群组名称</span>
              <input v-model.trim="createGroupForm.name" type="text" maxlength="60" placeholder="例如：设计讨论组" autocomplete="off" />
            </label>
            <label class="field">
              <span>描述（选填）</span>
              <textarea v-model.trim="createGroupForm.description" maxlength="500" rows="2" placeholder="这个群组用来讨论什么"></textarea>
            </label>
            <label class="field">
              <span>可见性</span>
              <UiSelect v-model="createGroupForm.kind" :options="groupVisibilityOptions" placeholder="选择群组可见性" />
            </label>
            <div class="field">
              <span>初始成员</span>
              <div v-if="users.length" class="chat-compose__members chat-compose__members--modal">
                <label v-for="user in users" :key="`pick-${user.id}`" class="chat-compose__member">
                  <input v-model="createGroupForm.memberUserIds" type="checkbox" :value="user.id" />
                  <strong>{{ user.displayName || user.username }}</strong>
                  <small>@{{ user.username }}</small>
                </label>
              </div>
              <p v-else class="chat-compose__hint">暂无其他可邀请的成员，创建后可在群组中添加。</p>
            </div>
            <footer class="modal-panel__footer modal-panel__footer--flush">
              <UiButton variant="secondary" type="button" :disabled="groupSubmitting" @click="closeModal">取消</UiButton>
              <UiButton type="submit" variant="default" :disabled="groupSubmitting || !createGroupForm.name.trim()">
                {{ groupSubmitting ? '创建中…' : '创建群组' }}
              </UiButton>
            </footer>
          </form>

          <div v-else class="modal-panel__body">
            <label class="field">
              <span>选择联系人</span>
              <input v-model="dmPickerQuery" type="search" placeholder="搜索姓名或用户名" autocomplete="off" />
            </label>
            <p v-if="!usersWithoutDm.length" class="chat-compose__hint">所有站内用户都已经有私信会话了。</p>
            <div v-else class="chat-compose__dm-list chat-compose__dm-list--modal">
              <button
                v-for="user in filteredDmUsers"
                :key="`dm-${user.id}`"
                type="button"
                class="chat-compose__dm"
                @click="chooseDmUser(user)"
              >
                <UiAvatar :src="user.avatarUrl" :fallback="user.displayName || user.username" size="sm" />
                <span class="chat-compose__dm-text">
                  <strong>{{ user.displayName || user.username }}</strong>
                  <span>@{{ user.username }}</span>
                </span>
              </button>
              <p v-if="!filteredDmUsers.length" class="chat-compose__hint">没有匹配的用户。</p>
            </div>
          </div>
        </section>
      </div>
    </Transition>
  </Teleport>
</template>
