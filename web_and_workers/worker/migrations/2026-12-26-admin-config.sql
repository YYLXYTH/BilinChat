-- Admin-editable runtime configuration stored in D1 site_settings (2026-12-26).
-- Replaces the former wrangler.toml [vars] block; all statements are idempotent
-- (INSERT OR IGNORE; the migration runner skips ADD COLUMN when it already exists).

INSERT OR IGNORE INTO site_settings (setting_key, setting_value) VALUES
  ('site_name', 'BilinChat'),
  ('site_icon_url', ''),
  ('allow_public_register', 'false'),
  ('max_message_length', '4000'),
  ('message_retention_days', '7'),
  ('soft_delete_retention_days', '60'),
  ('gc_batch_size', '500'),
  ('gc_max_batches_per_run', '20'),
  ('allowed_file_types', 'image/,video/,application/pdf,text/'),
  ('max_upload_mb', '20'),
  ('ntfy_allowed_hosts', 'ntfy.sh'),
  ('allow_local_push', 'false'),
  ('client_deep_link_base', '');

-- Per-user push preference: 1 = include message preview, 0 = generic body.
ALTER TABLE users ADD COLUMN push_include_preview INTEGER NOT NULL DEFAULT 1;

-- Promote the legacy env-based admin account. The former wrangler.toml default was
-- ADMIN_USERNAMES = "admin"; if a deployment customized ADMIN_USERNAMES, add those
-- usernames to the IN (...) list below before applying this migration.
UPDATE users
SET is_admin = 1
WHERE deleted_at IS NULL
  AND lower(username) IN ('admin');
