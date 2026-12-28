export const EXP_PER_MESSAGE = 5;
export const EXP_DAILY_CAP = 100;

export function levelFromExp(exp) {
  const safe = Math.max(0, Math.floor(Number(exp) || 0));
  return Math.floor(Math.sqrt(safe / 50)) + 1;
}

export function expForLevel(level) {
  const safe = Math.max(1, Math.floor(Number(level) || 1));
  return (safe - 1) * (safe - 1) * 50;
}

export function levelProgress(exp) {
  const safe = Math.max(0, Math.floor(Number(exp) || 0));
  const level = levelFromExp(safe);
  const currentLevelExp = expForLevel(level);
  const nextLevelExp = expForLevel(level + 1);
  const span = Math.max(1, nextLevelExp - currentLevelExp);
  return {
    level,
    exp: safe,
    currentLevelExp,
    nextLevelExp,
    progress: Math.min(1, Math.max(0, (safe - currentLevelExp) / span))
  };
}

export function utcDateKey(now = new Date()) {
  return new Date(now).toISOString().slice(0, 10);
}

/**
 * Daily-capped experience gain for a group message.
 * Keeps counters stable across message retention GC because they live on channel_members.
 */
export function computeExpGain(member, now = new Date()) {
  const currentExp = Math.max(0, Math.floor(Number(member?.exp) || 0));
  const today = utcDateKey(now);
  const sameDay = String(member?.exp_date || '') === today;
  const expToday = sameDay ? Math.max(0, Math.floor(Number(member?.exp_today) || 0)) : 0;
  const remaining = Math.max(0, EXP_DAILY_CAP - expToday);
  const gain = Math.min(EXP_PER_MESSAGE, remaining);
  const nextExp = currentExp + gain;
  return {
    gain,
    exp: nextExp,
    expDate: today,
    expToday: expToday + gain,
    level: levelFromExp(nextExp)
  };
}
