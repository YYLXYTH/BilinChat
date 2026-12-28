<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { copyImage, downloadFile } from '../../utils/media.js';

const props = defineProps({
  open: {
    type: Boolean,
    default: false
  },
  images: {
    type: Array,
    default: () => []
  },
  initialIndex: {
    type: Number,
    default: 0
  }
});

const emit = defineEmits(['close', 'forward', 'toast']);

const MIN_SCALE = 0.1;
const MAX_SCALE = 8;

const index = ref(0);
const scale = ref(1);
const rotation = ref(0);
const tx = ref(0);
const ty = ref(0);
const dragging = ref(false);
const loading = ref(false);
const loadError = ref(false);
const menuOpen = ref(false);
const menuStyle = ref({});
const actionBusy = ref(false);
const actualRatio = ref(0);

const stageEl = ref(null);
const canvasEl = ref(null);
const imgEl = ref(null);
const moreBtnEl = ref(null);
const menuEl = ref(null);

let dragState = null;
let suppressClick = false;

const imagesList = computed(() => (Array.isArray(props.images) ? props.images : []));
const current = computed(() => imagesList.value[index.value] || null);
const hasMultiple = computed(() => imagesList.value.length > 1);
const zoomLabel = computed(() => `${Math.round(scale.value * 100)}%`);
const imageTransform = computed(
  () =>
    `translate3d(${tx.value}px, ${ty.value}px, 0) scale(${scale.value}) rotate(${rotation.value}deg)`
);
const isActualSize = computed(
  () => actualRatio.value > 0 && Math.abs(scale.value - actualRatio.value) < 0.03
);
const isFit = computed(() => Math.abs(scale.value - 1) < 0.02 && rotation.value === 0);

function clamp(value, min, max) {
  return Math.min(Math.max(value, min), max);
}

function recomputeActualRatio() {
  const img = imgEl.value;
  if (!img?.clientWidth || !img.naturalWidth) {
    actualRatio.value = 0;
    return;
  }
  actualRatio.value = img.naturalWidth / img.clientWidth;
}

function resetView() {
  scale.value = 1;
  rotation.value = 0;
  tx.value = 0;
  ty.value = 0;
  dragging.value = false;
  dragState = null;
  menuOpen.value = false;
}

function clampPan() {
  if (scale.value <= 1) {
    tx.value = 0;
    ty.value = 0;
    return;
  }
  const stage = stageEl.value;
  const img = imgEl.value;
  if (!stage || !img) {
    return;
  }
  const displayWidth = img.clientWidth * scale.value;
  const displayHeight = img.clientHeight * scale.value;
  const maxX = Math.max(0, (displayWidth - stage.clientWidth) / 2);
  const maxY = Math.max(0, (displayHeight - stage.clientHeight) / 2);
  tx.value = clamp(tx.value, -maxX, maxX);
  ty.value = clamp(ty.value, -maxY, maxY);
}

function setScale(next) {
  const value = clamp(Number(next) || 1, MIN_SCALE, MAX_SCALE);
  scale.value = value;
  if (value <= 1) {
    tx.value = 0;
    ty.value = 0;
  } else {
    clampPan();
  }
}

function zoomIn() {
  setScale(scale.value * 1.25);
}

function zoomOut() {
  setScale(scale.value / 1.25);
}

function fitImage() {
  scale.value = 1;
  rotation.value = 0;
  tx.value = 0;
  ty.value = 0;
}

function actualSize() {
  recomputeActualRatio();
  if (actualRatio.value > 0) {
    scale.value = clamp(actualRatio.value, MIN_SCALE, MAX_SCALE);
  } else {
    scale.value = 1;
  }
  rotation.value = 0;
  tx.value = 0;
  ty.value = 0;
}

function toggleActual() {
  recomputeActualRatio();
  if (isActualSize.value) {
    fitImage();
  } else {
    actualSize();
  }
}

function rotate(delta) {
  rotation.value = (((rotation.value + delta) % 360) + 360) % 360;
  nextTick(() => clampPan());
}

function goTo(nextIndex) {
  const total = imagesList.value.length;
  if (!total) {
    return;
  }
  const resolved = ((nextIndex % total) + total) % total;
  if (resolved === index.value) {
    return;
  }
  index.value = resolved;
  resetView();
  loading.value = true;
  loadError.value = false;
  actualRatio.value = 0;
}

function prev() {
  goTo(index.value - 1);
}

function next() {
  goTo(index.value + 1);
}

function handleWheel(event) {
  if (!current.value) {
    return;
  }
  const factor = event.deltaY < 0 ? 1.12 : 1 / 1.12;
  setScale(scale.value * factor);
}

function handlePointerDown(event) {
  if (event.pointerType === 'mouse' && event.button !== 0) {
    return;
  }
  if (scale.value <= 1) {
    return;
  }
  dragging.value = true;
  suppressClick = true;
  dragState = {
    pointerId: event.pointerId,
    startX: event.clientX,
    startY: event.clientY,
    originX: tx.value,
    originY: ty.value
  };
  try {
    stageEl.value?.setPointerCapture?.(event.pointerId);
  } catch {
    // ignore pointer capture failures
  }
}

function handlePointerMove(event) {
  if (!dragging.value || !dragState) {
    return;
  }
  tx.value = dragState.originX + (event.clientX - dragState.startX);
  ty.value = dragState.originY + (event.clientY - dragState.startY);
  clampPan();
}

function handlePointerUp(event) {
  if (!dragging.value) {
    return;
  }
  dragging.value = false;
  dragState = null;
  try {
    if (event?.pointerId !== undefined) {
      stageEl.value?.releasePointerCapture?.(event.pointerId);
    }
  } catch {
    // ignore release failures
  }
  setTimeout(() => {
    suppressClick = false;
  }, 0);
}

function handleCanvasClick(event) {
  if (suppressClick) {
    suppressClick = false;
    return;
  }
  if (event.target === canvasEl.value || event.target === stageEl.value) {
    emit('close');
  }
}

function handleImageLoad() {
  loading.value = false;
  loadError.value = false;
  nextTick(() => recomputeActualRatio());
}

function handleImageError() {
  loading.value = false;
  loadError.value = true;
  actualRatio.value = 0;
}

function openInNewWindow() {
  menuOpen.value = false;
  if (current.value?.url) {
    window.open(current.value.url, '_blank', 'noopener,noreferrer');
  }
}

async function saveAs() {
  menuOpen.value = false;
  const item = current.value;
  if (!item?.url || actionBusy.value) {
    return;
  }
  actionBusy.value = true;
  try {
    const ok = await downloadFile(item.url, item.name || 'image');
    emit('toast', ok ? `已开始下载：${item.name || '图片'}` : '已在新窗口打开下载链接');
  } finally {
    actionBusy.value = false;
  }
}

async function copyImageAction() {
  menuOpen.value = false;
  const item = current.value;
  if (!item?.url || actionBusy.value) {
    return;
  }
  actionBusy.value = true;
  try {
    const method = await copyImage(item.url);
    emit('toast', method === 'image' ? '图片已复制到剪贴板' : '已复制图片链接');
  } catch (error) {
    emit('toast', error?.message || '复制失败，请手动复制图片链接');
  } finally {
    actionBusy.value = false;
  }
}

function forwardAction() {
  menuOpen.value = false;
  const message = current.value?.message;
  if (!message) {
    return;
  }
  emit('forward', message);
}

function positionMenu() {
  const btn = moreBtnEl.value;
  if (!btn || typeof window === 'undefined') {
    return;
  }
  const rect = btn.getBoundingClientRect();
  const viewportWidth = window.innerWidth;
  const viewportHeight = window.innerHeight;
  const right = Math.max(8, viewportWidth - rect.right - 6);
  const bottom = viewportHeight - rect.top + 12;
  menuStyle.value = { right: `${right}px`, bottom: `${bottom}px` };
  nextTick(() => {
    const menu = menuEl.value;
    if (!menu) {
      return;
    }
    const menuRect = menu.getBoundingClientRect();
    if (menuRect.top < 8) {
      let nextRight = right;
      if (menuRect.left < 8) {
        nextRight = Math.max(8, viewportWidth - 8 - menuRect.width);
      }
      menuStyle.value = { right: `${nextRight}px`, top: `${rect.bottom + 10}px` };
      return;
    }
    if (menuRect.left < 8) {
      const nextRight = Math.max(8, viewportWidth - 8 - menuRect.width);
      menuStyle.value = { right: `${nextRight}px`, bottom: `${bottom}px` };
    }
  });
}

function toggleMenu() {
  if (menuOpen.value) {
    menuOpen.value = false;
    return;
  }
  menuOpen.value = true;
  positionMenu();
}

function handleWindowPointerDown(event) {
  if (!menuOpen.value) {
    return;
  }
  if (
    event.target instanceof Element &&
    event.target.closest('.image-viewer__more-wrap, .image-viewer__menu')
  ) {
    return;
  }
  menuOpen.value = false;
}

function handleWindowKeydown(event) {
  if (!props.open) {
    return;
  }
  // Yield to the forward picker when it is stacked above the viewer.
  if (typeof document !== 'undefined' && document.querySelector('.forward-picker-backdrop')) {
    return;
  }
  const key = event.key;
  if (key === 'Escape') {
    event.preventDefault();
    if (menuOpen.value) {
      menuOpen.value = false;
      return;
    }
    emit('close');
    return;
  }
  if (key === 'ArrowLeft') {
    event.preventDefault();
    prev();
    return;
  }
  if (key === 'ArrowRight') {
    event.preventDefault();
    next();
    return;
  }
  if (key === '+' || key === '=') {
    event.preventDefault();
    zoomIn();
    return;
  }
  if (key === '-' || key === '_') {
    event.preventDefault();
    zoomOut();
    return;
  }
  if (key === '0') {
    event.preventDefault();
    fitImage();
  }
}

function handleWindowResize() {
  if (props.open) {
    recomputeActualRatio();
    clampPan();
    if (menuOpen.value) {
      positionMenu();
    }
  }
}

function syncFromProps() {
  const total = imagesList.value.length;
  if (!total) {
    index.value = 0;
    return;
  }
  index.value = clamp(Math.round(Number(props.initialIndex) || 0), 0, total - 1);
  resetView();
  loading.value = true;
  loadError.value = false;
  actualRatio.value = 0;
}

watch(
  () => props.open,
  (isOpen) => {
    if (isOpen) {
      syncFromProps();
    } else {
      menuOpen.value = false;
      dragging.value = false;
      dragState = null;
    }
  }
);

watch(
  () => props.initialIndex,
  () => {
    if (props.open) {
      syncFromProps();
    }
  }
);

watch(
  () => imagesList.value.length,
  (total) => {
    if (!props.open) {
      return;
    }
    if (!total) {
      emit('close');
      return;
    }
    if (index.value > total - 1) {
      index.value = total - 1;
      resetView();
    }
  }
);

onMounted(() => {
  window.addEventListener('pointerdown', handleWindowPointerDown);
  window.addEventListener('keydown', handleWindowKeydown);
  window.addEventListener('resize', handleWindowResize);
});

onBeforeUnmount(() => {
  window.removeEventListener('pointerdown', handleWindowPointerDown);
  window.removeEventListener('keydown', handleWindowKeydown);
  window.removeEventListener('resize', handleWindowResize);
});
</script>

<template>
  <Teleport to="body">
    <Transition name="image-viewer">
      <div
        v-if="open && current"
        class="image-viewer"
        role="dialog"
        aria-modal="true"
        aria-label="图片查看器"
      >
        <header class="image-viewer__top">
          <div class="image-viewer__info">
            <span class="image-viewer__name">{{ current.name || '图片' }}</span>
            <span v-if="hasMultiple" class="image-viewer__counter">{{ index + 1 }} / {{ imagesList.length }}</span>
          </div>
          <button
            type="button"
            class="image-viewer__icon-btn image-viewer__close"
            aria-label="关闭图片查看器"
            title="关闭 (Esc)"
            @click="emit('close')"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="m6 6 12 12M18 6 6 18" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="2" />
            </svg>
          </button>
        </header>

        <div
          ref="stageEl"
          class="image-viewer__stage"
          :class="{ 'image-viewer__stage--dragging': dragging, 'image-viewer__stage--zoomed': scale > 1 }"
          @wheel.prevent="handleWheel"
          @pointerdown="handlePointerDown"
          @pointermove="handlePointerMove"
          @pointerup="handlePointerUp"
          @pointercancel="handlePointerUp"
        >
          <button
            v-if="hasMultiple"
            type="button"
            class="image-viewer__nav image-viewer__nav--prev"
            aria-label="上一张"
            title="上一张 (←)"
            @pointerdown.stop
            @click.stop="prev"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="m14.5 5-7 7 7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2.2" />
            </svg>
          </button>

          <div
            ref="canvasEl"
            class="image-viewer__canvas"
            @dblclick="toggleActual"
            @click="handleCanvasClick"
          >
            <div v-if="loading" class="image-viewer__spinner" aria-hidden="true"></div>
            <img
              ref="imgEl"
              :key="current.key"
              class="image-viewer__img"
              :class="{
                'image-viewer__img--dragging': dragging,
                'image-viewer__img--hidden': loadError,
                'image-viewer__img--loading': loading
              }"
              :src="current.url"
              :alt="current.name || '图片'"
              :style="{ transform: imageTransform }"
              draggable="false"
              @load="handleImageLoad"
              @error="handleImageError"
            />
            <div v-if="loadError" class="image-viewer__error" role="alert">
              <span>图片加载失败</span>
              <button type="button" @click.stop="openInNewWindow">在新窗口打开</button>
            </div>
          </div>

          <button
            v-if="hasMultiple"
            type="button"
            class="image-viewer__nav image-viewer__nav--next"
            aria-label="下一张"
            title="下一张 (→)"
            @pointerdown.stop
            @click.stop="next"
          >
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="m9.5 5 7 7-7 7" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2.2" />
            </svg>
          </button>
        </div>

        <footer class="image-viewer__bar">
          <div class="image-viewer__tools" role="toolbar" aria-label="图片工具栏">
            <button
              type="button"
              class="image-viewer__tool"
              title="缩小 (-)"
              aria-label="缩小"
              @click="zoomOut"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M5 12h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="2" />
              </svg>
            </button>
            <span class="image-viewer__zoom" title="当前缩放">{{ zoomLabel }}</span>
            <button
              type="button"
              class="image-viewer__tool"
              title="放大 (+)"
              aria-label="放大"
              @click="zoomIn"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M12 5v14M5 12h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="2" />
              </svg>
            </button>

            <span class="image-viewer__sep" aria-hidden="true"></span>

            <button
              type="button"
              class="image-viewer__tool image-viewer__tool--text"
              :class="{ 'image-viewer__tool--active': isActualSize }"
              title="原始尺寸 1:1"
              @click="actualSize"
            >
              1:1
            </button>
            <button
              type="button"
              class="image-viewer__tool image-viewer__tool--text"
              :class="{ 'image-viewer__tool--active': isFit }"
              title="适应屏幕 (0)"
              @click="fitImage"
            >
              适屏
            </button>

            <span class="image-viewer__sep" aria-hidden="true"></span>

            <button
              type="button"
              class="image-viewer__tool"
              title="向左旋转"
              aria-label="向左旋转"
              @click="rotate(-90)"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M4.5 9.5A8 8 0 1 1 5 16" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8" />
                <path d="M4.5 4.5v5h5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
              </svg>
            </button>
            <button
              type="button"
              class="image-viewer__tool"
              title="向右旋转"
              aria-label="向右旋转"
              @click="rotate(90)"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M19.5 9.5A8 8 0 1 0 19 16" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.8" />
                <path d="M19.5 4.5v5h-5" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
              </svg>
            </button>
            <button
              type="button"
              class="image-viewer__tool"
              title="下载"
              aria-label="下载图片"
              :disabled="actionBusy"
              @click="saveAs"
            >
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M12 4v11m0 0-4-4m4 4 4-4M5 19.5h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8" />
              </svg>
            </button>

            <div class="image-viewer__more-wrap">
              <button
                ref="moreBtnEl"
                type="button"
                class="image-viewer__tool"
                :class="{ 'image-viewer__tool--active': menuOpen }"
                title="更多"
                aria-label="更多操作"
                aria-haspopup="menu"
                :aria-expanded="menuOpen ? 'true' : 'false'"
                @click.stop="toggleMenu"
              >
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <circle cx="5.5" cy="12" r="1.6" fill="currentColor" />
                  <circle cx="12" cy="12" r="1.6" fill="currentColor" />
                  <circle cx="18.5" cy="12" r="1.6" fill="currentColor" />
                </svg>
              </button>
            </div>
          </div>
        </footer>

        <Teleport to="body">
          <Transition name="chat-pop">
            <div
              v-if="menuOpen"
              ref="menuEl"
              class="image-viewer__menu"
              role="menu"
              aria-label="更多操作"
              :style="menuStyle"
            >
              <button type="button" class="image-viewer__menu-item" role="menuitem" @click="openInNewWindow">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M13.5 5H19v5.5M19 5l-8 8M9 6.5H7A2 2 0 0 0 5 8.5v8A2 2 0 0 0 7 18.5h8a2 2 0 0 0 2-2v-2" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
                <span>在新窗口打开</span>
              </button>
              <button type="button" class="image-viewer__menu-item" role="menuitem" :disabled="actionBusy" @click="copyImageAction">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <rect x="8.5" y="8.5" width="11" height="11" rx="2" fill="none" stroke="currentColor" stroke-width="1.7" />
                  <path d="M15.5 8.5V6.5a2 2 0 0 0-2-2h-7a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h2" fill="none" stroke="currentColor" stroke-linecap="round" stroke-width="1.7" />
                </svg>
                <span>复制</span>
              </button>
              <button type="button" class="image-viewer__menu-item" role="menuitem" @click="forwardAction">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M4 11.5 20 4l-6.5 16-2.6-6.4L4 11.5Z" fill="none" stroke="currentColor" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
                <span>转发</span>
              </button>
              <button type="button" class="image-viewer__menu-item" role="menuitem" :disabled="actionBusy" @click="saveAs">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M12 4v11m0 0-4-4m4 4 4-4M5 19.5h14" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.7" />
                </svg>
                <span>另存为</span>
              </button>
            </div>
          </Transition>
        </Teleport>
      </div>
    </Transition>
  </Teleport>
</template>
