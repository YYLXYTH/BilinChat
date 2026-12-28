-- Message quote / forward metadata + multi-entry group announcements.

ALTER TABLE messages ADD COLUMN quote_json TEXT NOT NULL DEFAULT '';

CREATE TABLE IF NOT EXISTS channel_announcements (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  channel_id INTEGER NOT NULL,
  content TEXT NOT NULL DEFAULT '',
  created_by INTEGER NOT NULL,
  creator_name TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (channel_id) REFERENCES channels(id),
  FOREIGN KEY (created_by) REFERENCES users(id)
);

CREATE INDEX IF NOT EXISTS idx_channel_announcements_channel
  ON channel_announcements(channel_id, id DESC);

-- Seed existing announcements into history so nothing is lost.
INSERT INTO channel_announcements (channel_id, content, created_by, creator_name, created_at)
SELECT c.id,
       c.announcement,
       COALESCE(c.announcement_updated_by, c.created_by, (SELECT id FROM users ORDER BY id LIMIT 1), 1),
       COALESCE(u.display_name, '管理员'),
       COALESCE(c.announcement_updated_at, CURRENT_TIMESTAMP)
FROM channels c
LEFT JOIN users u ON u.id = c.announcement_updated_by
WHERE c.announcement <> '' AND c.deleted_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM channel_announcements a WHERE a.channel_id = c.id);
