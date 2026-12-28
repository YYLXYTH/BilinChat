-- RealtimeKit-backed calls: room_calls + call_participants.

CREATE TABLE IF NOT EXISTS room_calls (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  channel_id INTEGER NOT NULL,
  channel_kind TEXT NOT NULL CHECK (channel_kind IN ('public', 'private', 'dm')),
  kind TEXT NOT NULL CHECK (kind IN ('voice', 'video', 'screen')),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'ended')),
  created_by INTEGER NOT NULL,
  meeting_id TEXT,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  ended_at TEXT,
  FOREIGN KEY (channel_id) REFERENCES channels(id),
  FOREIGN KEY (created_by) REFERENCES users(id)
);

CREATE TABLE IF NOT EXISTS call_participants (
  call_id INTEGER NOT NULL,
  user_id INTEGER NOT NULL,
  role TEXT NOT NULL DEFAULT 'invited' CHECK (role IN ('creator', 'invited', 'joined')),
  invited_by INTEGER,
  joined_at TEXT,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (call_id, user_id),
  FOREIGN KEY (call_id) REFERENCES room_calls(id) ON DELETE CASCADE,
  FOREIGN KEY (user_id) REFERENCES users(id),
  FOREIGN KEY (invited_by) REFERENCES users(id)
);

CREATE INDEX IF NOT EXISTS idx_room_calls_channel_status
  ON room_calls(channel_id, status);

CREATE INDEX IF NOT EXISTS idx_room_calls_status_created
  ON room_calls(status, created_at DESC);

-- At most one active call per channel; starting a new call ends the previous one.
CREATE UNIQUE INDEX IF NOT EXISTS idx_room_calls_active_channel
  ON room_calls(channel_id)
  WHERE status = 'active';

CREATE INDEX IF NOT EXISTS idx_call_participants_user
  ON call_participants(user_id, call_id);

CREATE INDEX IF NOT EXISTS idx_call_participants_call
  ON call_participants(call_id, role);
