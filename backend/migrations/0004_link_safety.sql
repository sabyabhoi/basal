-- Link generation: bumped on every link and disconnect. A sync run captures it at start and
-- every write requires it to still match, so a run from an older link ends without writing.
-- last_health_user_id survives disconnects, so linking a different Google account later
-- still clears the previous account's synced rows.
ALTER TABLE users ADD COLUMN google_generation INTEGER NOT NULL DEFAULT 0;
ALTER TABLE users ADD COLUMN last_health_user_id TEXT;

-- Single-use tickets between the public OAuth callback and the authenticated
-- POST /api/google/complete. ticket_hash is the SHA-256 of the ticket; code_enc is the OAuth
-- code encrypted with TOKEN_ENCRYPTION_KEY.
CREATE TABLE oauth_tickets (
  ticket_hash BLOB PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  code_enc BLOB NOT NULL,
  scope TEXT NOT NULL,
  expires_at INTEGER NOT NULL
) STRICT;

CREATE INDEX oauth_tickets_expires_at ON oauth_tickets(expires_at);
