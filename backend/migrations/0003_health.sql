-- Google Health link and synced data. Times are unix seconds (UTC); *_offset_s is the event's
-- UTC offset in seconds, so the API can show local wall time. Dates are civil 'YYYY-MM-DD'.

CREATE TABLE google_connections (
  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  health_user_id TEXT,
  refresh_token_enc BLOB NOT NULL,
  access_token_enc BLOB NOT NULL,
  access_expires_at INTEGER NOT NULL,
  refresh_expires_at INTEGER,
  -- Space-separated scope keys: activity, health_metrics, sleep.
  granted_scopes TEXT NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('connected', 'needs_reauth', 'account_not_linked')),
  connected_at INTEGER NOT NULL,
  last_sync_at INTEGER,
  last_sync_error TEXT,
  backfill_complete INTEGER NOT NULL DEFAULT 0,
  utc_offset_s INTEGER NOT NULL DEFAULT 0
) STRICT;

-- state_hash is the SHA-256 of the OAuth state; the state itself is never stored.
CREATE TABLE oauth_states (
  state_hash BLOB PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires_at INTEGER NOT NULL
) STRICT;

CREATE INDEX oauth_states_expires_at ON oauth_states(expires_at);

CREATE TABLE user_settings (
  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  step_goal INTEGER NOT NULL DEFAULT 8000
) STRICT;

CREATE TABLE daily_metrics (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  metric TEXT NOT NULL CHECK (metric IN
    ('steps', 'distance', 'resting_hr', 'hrv', 'spo2', 'breathing_rate', 'skin_temp')),
  date TEXT NOT NULL,
  value REAL NOT NULL,
  PRIMARY KEY (user_id, metric, date)
) STRICT;

CREATE TABLE hourly_steps (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  date TEXT NOT NULL,
  hour INTEGER NOT NULL CHECK (hour BETWEEN 0 AND 23),
  steps INTEGER NOT NULL,
  PRIMARY KEY (user_id, date, hour)
) STRICT;

CREATE TABLE heart_rate_5min (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  start_utc INTEGER NOT NULL,
  utc_offset_s INTEGER NOT NULL,
  date TEXT NOT NULL,
  avg REAL NOT NULL,
  min INTEGER NOT NULL,
  max INTEGER NOT NULL,
  PRIMARY KEY (user_id, start_utc)
) STRICT;

CREATE INDEX heart_rate_5min_date ON heart_rate_5min(user_id, date);

-- id is Google's dataPointName.
CREATE TABLE sleep_sessions (
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  id TEXT NOT NULL,
  date TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  start_offset_s INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  end_offset_s INTEGER NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('stages', 'classic')),
  is_main INTEGER NOT NULL,
  processed INTEGER NOT NULL,
  in_bed_min INTEGER NOT NULL,
  asleep_min INTEGER NOT NULL,
  awake_min INTEGER NOT NULL,
  minutes_to_fall_asleep INTEGER,
  PRIMARY KEY (user_id, id)
) STRICT;

CREATE INDEX sleep_sessions_date ON sleep_sessions(user_id, date);

CREATE TABLE sleep_segments (
  user_id INTEGER NOT NULL,
  session_id TEXT NOT NULL,
  start_utc INTEGER NOT NULL,
  end_utc INTEGER NOT NULL,
  stage TEXT NOT NULL CHECK (stage IN ('awake', 'rem', 'light', 'deep', 'restless', 'asleep')),
  PRIMARY KEY (user_id, session_id, start_utc),
  FOREIGN KEY (user_id, session_id) REFERENCES sleep_sessions(user_id, id) ON DELETE CASCADE
) STRICT;
