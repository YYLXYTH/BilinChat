import { getRuntimeConfig } from './db.js';
import { drainPendingR2Deletes, scheduleR2Delete } from './files.js';

const MAX_ERROR_LENGTH = 500;

async function getGcConfig(db) {
  const settings = await getRuntimeConfig(db);
  return {
    messageRetentionDays: settings.messageRetentionDays,
    softDeleteRetentionDays: settings.softDeleteRetentionDays,
    batchSize: settings.gcBatchSize,
    maxBatchesPerRun: settings.gcMaxBatchesPerRun
  };
}

function safeErrorMessage(error) {
  return String(error?.message || error || 'unknown_error').slice(0, MAX_ERROR_LENGTH);
}

function placeholders(length) {
  return Array.from({ length }, () => '?').join(', ');
}

function uniqueKeys(keys) {
  return [...new Set(
    keys
      .map((value) => String(value || '').trim())
      .filter(Boolean)
  )];
}

function createSummary() {
  return {
    expiredMessagesDeleted: 0,
    messageDeletionsPruned: 0,
    invitesDeleted: 0,
    channelsDeleted: 0,
    channelMembersDeleted: 0,
    channelMessagesDeleted: 0,
    channelReadsDeleted: 0,
    channelDeletionsDeleted: 0,
    usersDeleted: 0,
    userMessagesDeleted: 0,
    userMembershipsDeleted: 0,
    userPushSubscriptionsDeleted: 0,
    userReadsDeleted: 0,
    r2Deleted: 0,
    r2DeleteErrors: 0,
    r2SkippedReferenced: 0
  };
}

function normalizeIds(values) {
  return [
    ...new Set(
      (Array.isArray(values) ? values : [])
        .map((value) => Number(value))
        .filter((value) => Number.isFinite(value) && value > 0)
    )
  ];
}

async function deleteRowsByIds(db, table, column, ids) {
  const unique = normalizeIds(ids);
  if (!unique.length) {
    return 0;
  }
  const result = await db
    .prepare(
      `DELETE FROM ${table} WHERE ${column} IN (${placeholders(unique.length)})`
    )
    .bind(...unique)
    .run();
  return Number(result.meta?.changes || 0);
}

async function runCleanupStep(label, fn, fallback = 0) {
  try {
    return await fn();
  } catch (error) {
    console.error(`gc cleanup failed (${label})`, safeErrorMessage(error));
    return fallback;
  }
}

async function safeDeleteRowsByIds(db, table, column, ids) {
  return runCleanupStep(
    `delete ${table} by ${column}`,
    () => deleteRowsByIds(db, table, column, ids),
    0
  );
}

async function collectMessageAttachmentsByColumn(db, column, values) {
  const unique = normalizeIds(values);
  if (!unique.length) {
    return [];
  }
  const { results } = await db
    .prepare(
      `SELECT attachment_key
       FROM messages
       WHERE ${column} IN (${placeholders(unique.length)})
         AND attachment_key IS NOT NULL`
    )
    .bind(...unique)
    .all();
  return results.map((row) => row.attachment_key);
}

async function ensureGcSchema(_db) {
  // Schema migrations are handled explicitly via worker/migrations.
}

async function processR2CandidateKeys(env, _db, keys, summary) {
  const unique = uniqueKeys(keys);
  if (!unique.length) {
    return;
  }
  try {
    const result = await scheduleR2Delete(env, unique);
    summary.r2Deleted += Number(result.deleted || 0);
    summary.r2SkippedReferenced += Number(result.skipped || 0);
    summary.r2DeleteErrors += Number(result.errors || 0);
  } catch (error) {
    summary.r2DeleteErrors += unique.length;
    console.error('gc R2 delete queue failed', safeErrorMessage(error));
  }
}

async function deleteCallParticipantsByChannel(db, channelIds) {
  const unique = normalizeIds(channelIds);
  if (!unique.length) {
    return 0;
  }
  const result = await db
    .prepare(
      `DELETE FROM call_participants
       WHERE call_id IN (
         SELECT id FROM room_calls WHERE channel_id IN (${placeholders(unique.length)})
       )`
    )
    .bind(...unique)
    .run();
  return Number(result.meta?.changes || 0);
}

async function deleteCallParticipantsByUser(db, userIds) {
  const unique = normalizeIds(userIds);
  if (!unique.length) {
    return 0;
  }
  const marks = placeholders(unique.length);
  const result = await db
    .prepare(
      `DELETE FROM call_participants
       WHERE user_id IN (${marks})
          OR invited_by IN (${marks})
          OR call_id IN (SELECT id FROM room_calls WHERE created_by IN (${marks}))`
    )
    .bind(...unique, ...unique, ...unique)
    .run();
  return Number(result.meta?.changes || 0);
}

async function deleteUserMessageDependents(db, userIds) {
  const unique = normalizeIds(userIds);
  if (!unique.length) {
    return;
  }
  const marks = placeholders(unique.length);
  // Children of messages must be removed before messages/users; run each table
  // independently so one failure does not roll back the other cleanup.
  await runCleanupStep('delete user message_mentions', () =>
    db
      .prepare(
        `DELETE FROM message_mentions
         WHERE user_id IN (${marks})
            OR message_id IN (SELECT id FROM messages WHERE sender_id IN (${marks}))`
      )
      .bind(...unique, ...unique)
      .run()
  );
  await runCleanupStep('delete user message_essences', () =>
    db
      .prepare(
        `DELETE FROM message_essences
         WHERE added_by IN (${marks})
            OR message_id IN (SELECT id FROM messages WHERE sender_id IN (${marks}))`
      )
      .bind(...unique, ...unique)
      .run()
  );
}

async function deleteMessageDependents(db, messageIds) {
  const unique = normalizeIds(messageIds);
  if (!unique.length) {
    return;
  }
  const marks = placeholders(unique.length);
  await runCleanupStep('delete message_mentions', () =>
    db.prepare(`DELETE FROM message_mentions WHERE message_id IN (${marks})`).bind(...unique).run()
  );
  await runCleanupStep('delete message_essences', () =>
    db.prepare(`DELETE FROM message_essences WHERE message_id IN (${marks})`).bind(...unique).run()
  );
}

async function runExpiredMessagesStep(env, config, summary) {
  let batches = 0;

  while (batches < config.maxBatchesPerRun) {
    const { results } = await env.DB.prepare(
      `SELECT id, attachment_key
       FROM messages
       WHERE created_at < datetime('now', ?)
       ORDER BY id ASC
       LIMIT ?`
    )
      .bind(`-${config.messageRetentionDays} day`, config.batchSize)
      .all();

    if (!results.length) {
      break;
    }

    batches += 1;
    const ids = results.map((row) => Number(row.id));
    const keys = results.map((row) => row.attachment_key);
    await runCleanupStep('record expired message_deletions', () =>
      env.DB.prepare(
        `INSERT OR IGNORE INTO message_deletions (message_id, channel_id, deleted_at)
         SELECT id, channel_id, CURRENT_TIMESTAMP FROM messages WHERE id IN (${placeholders(ids.length)})`
      )
        .bind(...ids)
        .run()
    );
    await deleteMessageDependents(env.DB, ids);
    const deleted = await safeDeleteRowsByIds(
      env.DB,
      'messages',
      'id',
      ids
    );
    summary.expiredMessagesDeleted += deleted;
    if (deleted < ids.length) {
      // Do not schedule attachments for rows that survived a failed delete.
      break;
    }

    await processR2CandidateKeys(env, env.DB, keys, summary);

    if (results.length < config.batchSize) {
      break;
    }
  }
}

async function runPruneMessageDeletionsStep(env, config, summary) {
  const retentionDays = config.messageRetentionDays + 7;
  let batches = 0;

  while (batches < config.maxBatchesPerRun) {
    const result = await env.DB.prepare(
      `DELETE FROM message_deletions
       WHERE message_id IN (
         SELECT message_id
         FROM message_deletions
         WHERE deleted_at < datetime('now', ?)
         LIMIT ?
       )`
    )
      .bind(`-${retentionDays} day`, config.batchSize)
      .run();

    const changes = Number(result.meta?.changes || 0);
    summary.messageDeletionsPruned += changes;
    batches += 1;

    if (changes < config.batchSize) {
      break;
    }
  }
}

async function runHardDeleteInvitesStep(env, config, summary) {
  let batches = 0;

  while (batches < config.maxBatchesPerRun) {
    const { results } = await env.DB.prepare(
      `SELECT id
       FROM registration_invites
       WHERE deleted_at IS NOT NULL
         AND deleted_at < datetime('now', ?)
       ORDER BY id ASC
       LIMIT ?`
    )
      .bind(`-${config.softDeleteRetentionDays} day`, config.batchSize)
      .all();

    if (!results.length) {
      break;
    }

    batches += 1;
    const ids = results.map((row) => Number(row.id));
    summary.invitesDeleted += await safeDeleteRowsByIds(
      env.DB,
      'registration_invites',
      'id',
      ids
    );

    if (results.length < config.batchSize) {
      break;
    }
  }
}

async function runHardDeleteChannelsStep(env, config, summary) {
  let batches = 0;

  while (batches < config.maxBatchesPerRun) {
    const { results } = await env.DB.prepare(
      `SELECT id, avatar_key
       FROM channels
       WHERE deleted_at IS NOT NULL
         AND deleted_at < datetime('now', ?)
       ORDER BY id ASC
       LIMIT ?`
    )
      .bind(`-${config.softDeleteRetentionDays} day`, config.batchSize)
      .all();

    if (!results.length) {
      break;
    }

    batches += 1;
    const channelIds = results.map((row) => Number(row.id));
    const avatarKeys = results.map((row) => row.avatar_key);
    const attachmentKeys = await runCleanupStep(
      'collect channel message attachments',
      () => collectMessageAttachmentsByColumn(env.DB, 'channel_id', channelIds),
      []
    );

    // Delete children before parents (FKs: message_mentions/message_essences ->
    // messages -> channels; call_participants -> room_calls -> channels;
    // channel_announcements/channel_members -> channels) and isolate each step.
    summary.channelMessagesDeleted += await safeDeleteRowsByIds(
      env.DB,
      'message_mentions',
      'channel_id',
      channelIds
    );
    await safeDeleteRowsByIds(env.DB, 'message_essences', 'channel_id', channelIds);
    summary.channelMessagesDeleted += await safeDeleteRowsByIds(
      env.DB,
      'messages',
      'channel_id',
      channelIds
    );
    await safeDeleteRowsByIds(env.DB, 'channel_announcements', 'channel_id', channelIds);
    await runCleanupStep('delete channel call_participants', () =>
      deleteCallParticipantsByChannel(env.DB, channelIds)
    );
    await safeDeleteRowsByIds(env.DB, 'room_calls', 'channel_id', channelIds);
    summary.channelMembersDeleted += await safeDeleteRowsByIds(
      env.DB,
      'channel_members',
      'channel_id',
      channelIds
    );
    summary.channelReadsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'room_reads',
      'channel_id',
      channelIds
    );
    await safeDeleteRowsByIds(env.DB, 'user_room_settings', 'channel_id', channelIds);
    summary.channelDeletionsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'message_deletions',
      'channel_id',
      channelIds
    );
    summary.channelsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'channels',
      'id',
      channelIds
    );

    await processR2CandidateKeys(
      env,
      env.DB,
      [...attachmentKeys, ...avatarKeys],
      summary
    );

    if (results.length < config.batchSize) {
      break;
    }
  }
}

async function clearUserReferences(env, userIds) {
  const marks = placeholders(userIds.length);
  // Null out nullable FK references to users before the user row is deleted.
  // Each update is isolated so one failing table does not abort the others.
  const updates = [
    [
      'channels.created_by',
      `UPDATE channels
       SET created_by = NULL
       WHERE created_by IN (${marks})`
    ],
    [
      'registration_invites.created_by',
      `UPDATE registration_invites
       SET created_by = NULL
       WHERE created_by IN (${marks})`
    ],
    [
      'registration_invites.consumed_by_user_id',
      `UPDATE registration_invites
       SET consumed_by_user_id = NULL
       WHERE consumed_by_user_id IN (${marks})`
    ],
    [
      'channel_members.invited_by',
      `UPDATE channel_members
       SET invited_by = NULL
       WHERE invited_by IN (${marks})`
    ]
  ];
  for (const [label, sql] of updates) {
    await runCleanupStep(`clear ${label}`, () =>
      env.DB.prepare(sql).bind(...userIds).run()
    );
  }
}

async function runHardDeleteUsersStep(env, config, summary) {
  let batches = 0;

  while (batches < config.maxBatchesPerRun) {
    const { results } = await env.DB.prepare(
      `SELECT id, avatar_key
       FROM users
       WHERE deleted_at IS NOT NULL
         AND deleted_at < datetime('now', ?)
       ORDER BY id ASC
       LIMIT ?`
    )
      .bind(`-${config.softDeleteRetentionDays} day`, config.batchSize)
      .all();

    if (!results.length) {
      break;
    }

    batches += 1;
    const userIds = results.map((row) => Number(row.id));
    const avatarKeys = results.map((row) => row.avatar_key);
    const attachmentKeys = await runCleanupStep(
      'collect user message attachments',
      () => collectMessageAttachmentsByColumn(env.DB, 'sender_id', userIds),
      []
    );

    // Delete children before parents (FKs: call_participants -> room_calls ->
    // users; message_mentions/message_essences -> messages -> users;
    // channel_members/channel_announcements/registration_invites -> users).
    // Each cleanup step is isolated so one failure does not abort the rest.
    await clearUserReferences(env, userIds);
    await runCleanupStep('delete user call_participants', () =>
      deleteCallParticipantsByUser(env.DB, userIds)
    );
    await safeDeleteRowsByIds(env.DB, 'room_calls', 'created_by', userIds);
    await safeDeleteRowsByIds(env.DB, 'channel_announcements', 'created_by', userIds);
    await deleteUserMessageDependents(env.DB, userIds);
    summary.userMessagesDeleted += await safeDeleteRowsByIds(
      env.DB,
      'messages',
      'sender_id',
      userIds
    );
    summary.userMembershipsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'channel_members',
      'user_id',
      userIds
    );
    summary.userPushSubscriptionsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'push_subscriptions',
      'user_id',
      userIds
    );
    summary.userReadsDeleted += await safeDeleteRowsByIds(
      env.DB,
      'room_reads',
      'user_id',
      userIds
    );
    await safeDeleteRowsByIds(env.DB, 'user_room_settings', 'user_id', userIds);
    summary.usersDeleted += await safeDeleteRowsByIds(
      env.DB,
      'users',
      'id',
      userIds
    );

    await processR2CandidateKeys(
      env,
      env.DB,
      [...attachmentKeys, ...avatarKeys],
      summary
    );

    if (results.length < config.batchSize) {
      break;
    }
  }
}

export async function runScheduledGc(env) {
  const config = await getGcConfig(env.DB);
  const summary = createSummary();
  await ensureGcSchema(env.DB);

  const steps = [
    ['expired messages', () => runExpiredMessagesStep(env, config, summary)],
    ['prune message deletions', () => runPruneMessageDeletionsStep(env, config, summary)],
    ['hard delete invites', () => runHardDeleteInvitesStep(env, config, summary)],
    ['hard delete channels', () => runHardDeleteChannelsStep(env, config, summary)],
    ['hard delete users', () => runHardDeleteUsersStep(env, config, summary)]
  ];
  for (const [label, run] of steps) {
    try {
      await run();
    } catch (error) {
      console.error(`gc step failed (${label})`, safeErrorMessage(error));
    }
  }
  await drainPendingR2Deletes(env, { limit: 100 }).catch((error) =>
    console.error('gc pending R2 drain failed', safeErrorMessage(error))
  );

  console.log(JSON.stringify({
    type: 'scheduled_gc_summary',
    config,
    summary
  }));

  return summary;
}
