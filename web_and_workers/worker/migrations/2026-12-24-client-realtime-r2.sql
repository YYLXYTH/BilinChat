-- Client realtime R2 (2026-12-24):
--   - message idempotency (client_msg_id) + attachment dimensions
--   - channels.last_message_id / updated_at denormalization
--   - message_deletions log for incremental sync
--   - push_subscriptions device metadata / failure tracking
ALTER TABLE messages ADD COLUMN client_msg_id TEXT;
ALTER TABLE messages ADD COLUMN attachment_width INTEGER;
ALTER TABLE messages ADD COLUMN attachment_height INTEGER;

CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_sender_client_msg
  ON messages(sender_id, client_msg_id)
  WHERE client_msg_id IS NOT NULL;

ALTER TABLE channels ADD COLUMN last_message_id INTEGER;
ALTER TABLE channels ADD COLUMN updated_at TEXT;

UPDATE channels
SET updated_at = COALESCE(created_at, CURRENT_TIMESTAMP)
WHERE updated_at IS NULL;

UPDATE channels
SET last_message_id = (
  SELECT MAX(m.id)
  FROM messages m
  WHERE m.channel_id = channels.id
    AND m.deleted_at IS NULL
);

CREATE TABLE IF NOT EXISTS message_deletions (
  message_id INTEGER PRIMARY KEY,
  channel_id INTEGER NOT NULL,
  deleted_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_message_deletions_deleted
  ON message_deletions(deleted_at);

CREATE INDEX IF NOT EXISTS idx_message_deletions_channel
  ON message_deletions(channel_id);

INSERT OR IGNORE INTO message_deletions (message_id, channel_id, deleted_at)
SELECT id, channel_id, COALESCE(deleted_at, CURRENT_TIMESTAMP)
FROM messages
WHERE deleted_at IS NOT NULL;

ALTER TABLE push_subscriptions ADD COLUMN device_id TEXT;
ALTER TABLE push_subscriptions ADD COLUMN platform TEXT;
ALTER TABLE push_subscriptions ADD COLUMN device_name TEXT;
ALTER TABLE push_subscriptions ADD COLUMN failure_count INTEGER NOT NULL DEFAULT 0;
ALTER TABLE push_subscriptions ADD COLUMN last_error TEXT;
ALTER TABLE push_subscriptions ADD COLUMN disabled_at TEXT;
