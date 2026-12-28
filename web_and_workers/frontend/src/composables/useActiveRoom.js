import { computed } from 'vue';

const DEFAULT_SETTINGS = {
  remark: '',
  isPinned: false,
  notifyMode: 'all',
  clearedBeforeMessageId: 0
};

function normalizeSettings(value) {
  return {
    remark: String(value?.remark || ''),
    isPinned: Boolean(value?.isPinned),
    notifyMode: ['all', 'mention', 'mute'].includes(value?.notifyMode) ? value.notifyMode : 'all',
    clearedBeforeMessageId: Number(value?.clearedBeforeMessageId || 0)
  };
}

export function useActiveRoom({ activeRoom, groupSettingsForm }) {
  const activeRoomKey = computed(() =>
    activeRoom.value?.kind && activeRoom.value?.id
      ? `${activeRoom.value.kind}:${activeRoom.value.id}`
      : ''
  );

  const canManageActiveRoom = computed(
    () =>
      Boolean(activeRoom.value) &&
      activeRoom.value.kind !== 'dm' &&
      Boolean(activeRoom.value.canManage)
  );

  const hasManageLayer = computed(() => Boolean(activeRoom.value));

  const activeRoomSubtitle = computed(() => {
    if (!activeRoom.value) {
      return '';
    }

    if (activeRoom.value.kind === 'dm') {
      const username = activeRoom.value.otherUser?.username;
      return username ? `@${username}` : '私信';
    }

    const parts = [];
    if (activeRoom.value.memberCount) {
      parts.push(`${activeRoom.value.memberCount} 位成员`);
    }
    parts.push(activeRoom.value.kind === 'private' ? '私有群组' : '公开群组');
    return parts.join(' · ');
  });

  function applyActiveChannel(channel) {
    activeRoom.value = {
      id: channel.id,
      kind: channel.kind,
      name: channel.name,
      description: channel.description || '',
      announcement: channel.announcement || '',
      announcementUpdatedAt: channel.announcementUpdatedAt || null,
      avatarUrl: channel.avatarUrl || '',
      avatarKey: channel.avatarKey || '',
      ownerDisplayName: channel.ownerDisplayName || '',
      canManage: Boolean(channel.canManage),
      canModerate:
        channel.canModerate !== undefined
          ? Boolean(channel.canModerate)
          : ['owner', 'admin'].includes(channel.myRole || ''),
      myRole: channel.myRole || '',
      memberCount: Number(channel.memberCount || 0),
      isMember: channel.isMember !== false,
      mySettings: normalizeSettings(channel.mySettings || channel.mySettingsRaw)
    };

    syncGroupSettingsForm();
  }

  function selectChannel(channel) {
    applyActiveChannel(channel);
  }

  function selectDm(dm) {
    activeRoom.value = {
      id: dm.id,
      kind: 'dm',
      name: dm.name || dm.otherUser?.displayName || '私信',
      description: '',
      announcement: '',
      avatarUrl: dm.avatarUrl || dm.otherUser?.avatarUrl || '',
      otherUser: dm.otherUser,
      mySettings: normalizeSettings(dm.mySettings)
    };
    syncGroupSettingsForm();
  }

  function syncGroupSettingsForm() {
    groupSettingsForm.name = activeRoom.value?.name || '';
    groupSettingsForm.description = activeRoom.value?.description || '';
    groupSettingsForm.announcement = activeRoom.value?.announcement || '';
    groupSettingsForm.avatarUrl = activeRoom.value?.avatarUrl || '';
    groupSettingsForm.avatarKey = activeRoom.value?.avatarKey || '';
  }

  function roomLabel(room) {
    if (!room) {
      return '未选择会话';
    }

    if (room.kind === 'dm') {
      return room.otherUser?.displayName || room.name || '私信';
    }

    return room.name;
  }

  return {
    activeRoomKey,
    canManageActiveRoom,
    hasManageLayer,
    activeRoomSubtitle,
    applyActiveChannel,
    selectChannel,
    selectDm,
    syncGroupSettingsForm,
    roomLabel,
    normalizeSettings,
    DEFAULT_SETTINGS
  };
}
