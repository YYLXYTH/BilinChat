-- Message editing stores edited_at on messages. Idempotent via migrate-d1.mjs
-- skipping ALTER TABLE ADD COLUMN when the column already exists.
ALTER TABLE messages ADD COLUMN edited_at TEXT;
