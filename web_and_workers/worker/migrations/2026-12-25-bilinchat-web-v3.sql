-- BilinChat web v3 (2026-12-25):
--   - case-insensitive usernames + admin reservation hardening
--   - group announcement, per-group nickname / title / activity level
--   - per-user room preferences (remark / pin / notify mode / cleared watermark)
--   - message mentions, message essences, attachment lookup index
--   - channel-scoped client message idempotency
ALTER TABLE users ADD COLUMN username_lower TEXT;

UPDATE users
SET username_lower = lower(trim(username))
WHERE username_lower IS NULL OR username_lower = '';

UPDATE users
SET username_lower = username_lower || '_' || id
WHERE username_lower IN (
  SELECT username_lower
  FROM users
  GROUP BY username_lower
  HAVING COUNT(*) > 1
)
AND id NOT IN (
  SELECT MIN(id)
  FROM users
  GROUP BY username_lower
  HAVING COUNT(*) > 1
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_users_username_lower
  ON users(username_lower)
  WHERE username_lower IS NOT NULL;

ALTER TABLE channels ADD COLUMN announcement TEXT NOT NULL DEFAULT '';
ALTER TABLE channels ADD COLUMN announcement_updated_at TEXT;
ALTER TABLE channels ADD COLUMN announcement_updated_by INTEGER;

ALTER TABLE channel_members ADD COLUMN nickname TEXT NOT NULL DEFAULT '';
ALTER TABLE channel_members ADD COLUMN title TEXT NOT NULL DEFAULT '';
ALTER TABLE channel_members ADD COLUMN exp INTEGER NOT NULL DEFAULT 0;
ALTER TABLE channel_members ADD COLUMN exp_date TEXT NOT NULL DEFAULT '';
ALTER TABLE channel_members ADD COLUMN exp_today INTEGER NOT NULL DEFAULT 0;

ALTER TABLE messages ADD COLUMN mention_all INTEGER NOT NULL DEFAULT 0;

DROP INDEX IF EXISTS idx_messages_sender_client_msg;

CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_channel_sender_client_msg
  ON messages(channel_id, sender_id, client_msg_id)
  WHERE client_msg_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_messages_channel_attachment
  ON messages(channel_id, id DESC)
  WHERE attachment_key IS NOT NULL AND deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_channel_members_user
  ON channel_members(user_id, channel_id);

CREATE TABLE IF NOT EXISTS user_room_settings (
  user_id INTEGER NOT NULL,
  channel_id INTEGER NOT NULL,
  remark TEXT NOT NULL DEFAULT '',
  is_pinned INTEGER NOT NULL DEFAULT 0,
  notify_mode TEXT NOT NULL DEFAULT 'all' CHECK (notify_mode IN ('all', 'mention', 'mute')),
  cleared_before_message_id INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (user_id, channel_id)
);

CREATE INDEX IF NOT EXISTS idx_user_room_settings_pinned
  ON user_room_settings(user_id, is_pinned);

CREATE TABLE IF NOT EXISTS message_mentions (
  message_id INTEGER NOT NULL,
  user_id INTEGER NOT NULL,
  channel_id INTEGER NOT NULL,
  PRIMARY KEY (message_id, user_id),
  FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_message_mentions_user
  ON message_mentions(user_id, channel_id, message_id);

CREATE TABLE IF NOT EXISTS message_essences (
  message_id INTEGER PRIMARY KEY,
  channel_id INTEGER NOT NULL,
  added_by INTEGER,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_message_essences_channel
  ON message_essences(channel_id, created_at DESC);

INSERT OR IGNORE INTO site_settings (setting_key, setting_value)
VALUES ('allow_public_register', 'false');
