<script setup>
defineProps({
  siteIconUrl: {
    type: String,
    default: ''
  },
  siteName: {
    type: String,
    default: 'BilinChat'
  },
  message: {
    type: String,
    default: '选择一个会话开始聊天'
  },
  description: {
    type: String,
    default: '从左侧会话列表选择联系人或群组，也可以新建群组或发起私信。'
  }
});
</script>

<template>
  <div class="chat-empty-state chat-empty-state--watermark">
    <div class="chat-empty-state__watermark" aria-hidden="true">
      <img :src="siteIconUrl || '/logo.svg'" alt="" />
      <span>{{ siteName }}</span>
    </div>
    <strong>{{ message }}</strong>
    <p>{{ description }}</p>
  </div>
</template>
