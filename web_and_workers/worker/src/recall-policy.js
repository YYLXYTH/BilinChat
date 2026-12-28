export const RECALL_WINDOW_SECONDS = 120;

/**
 * 消息撤回权限：
 * - 管理员 / 群主：任意时间可撤回任意成员的消息；
 * - 普通成员：仅可撤回自己发送且发送时间不超过 2 分钟的消息。
 */
export function evaluateRecallPermission({ isSelf, isPrivileged, ageSeconds }) {
  if (isPrivileged) {
    return { allowed: true, recalledBy: isSelf ? 'self' : 'moderator' };
  }
  if (!isSelf) {
    return {
      allowed: false,
      status: 403,
      code: 'FORBIDDEN',
      message: '只能撤回自己的消息'
    };
  }
  const age = Number(ageSeconds);
  if (Number.isFinite(age) && age > RECALL_WINDOW_SECONDS) {
    return {
      allowed: false,
      status: 403,
      code: 'RECALL_EXPIRED',
      message: '超过 2 分钟的消息不能撤回'
    };
  }
  return { allowed: true, recalledBy: 'self' };
}
