# Architecture

```mermaid
flowchart TD
  W[Fitbit / Pixel Watch] --> GH[Google Health app]
  GH --> API[Google Health API v4]
  API -->|poll every 30 min| S[Basal backend]
  S --> DB[(SQLite)]
  A[Basal app] -->|bearer JSON| S
```

- **Backend** (`backend/`): Rust 2024, axum 0.8, SQLite (rusqlite with a deadpool pool). One binary, `basal`, runs behind Caddy on a VPS. It owns the Google OAuth client, the refresh tokens, the sync engine and every derived number.
- **App** (`mobile/`): Flutter, iOS and Android. It is online-only in v1 and always reads from the backend. It never talks to Google except to open the consent page in the system browser.
- **Contract:** `docs/openapi.yaml`. Score maths: `docs/scores.md`.
- **Hosting:** the user picks a server URL at sign-in. The default is the author's paid instance, or they enter their own. Each server is a separate deployment with its own Google Cloud project.

## Why the cloud API, not Health Connect or HealthKit

The legacy Fitbit Web API was turned off on 2026-11-02 and now returns 410. The Google Health API is its successor. It works the same on iOS and Android and includes HRV, SpO2 and skin temperature on both. On-device stores each miss some of these: Health Connect has no SpO2 from Google Health, and HealthKit has no HRV or skin temperature. Holding the token on the server also enables background sync and, later, webhooks.

The trade-off is that every Google Health scope is *Restricted*:

- **Unverified OAuth clients** are capped at 100 users.
- **Testing publishing status:** refresh tokens expire after 7 days, and users must reconnect weekly.
- **The paid instance** needs Google's restricted-scope verification and a security assessment before launch.

## Google OAuth flow

```mermaid
sequenceDiagram
  participant App
  participant Server
  participant Google
  App->>Server: POST /api/google/connect
  Server-->>App: authorize_url (state)
  App->>Google: open in system browser
  Google->>Server: GET /api/google/callback?code&state
  Server-->>App: 302 basal://oauth?status=pending&ticket=T
  App->>Server: POST /api/google/complete {ticket: T} (bearer)
  Server->>Google: exchange code, GET users/me/identity
  Server-->>App: 200 Connection (backfill started)
  App->>Server: GET /api/connection (poll)
```

- **State:** 32 random bytes in base64url. Only the SHA-256 is stored in `oauth_states`, with the user id, and it expires after 10 minutes. It is single-use and deleted on first callback.
- **Ticket (account-linking CSRF guard):** the public callback never links. It consumes the state and stores the code, encrypted with `TOKEN_ENCRYPTION_KEY`, in `oauth_tickets` under the SHA-256 of a new 32-byte ticket, for the state's user, valid 10 minutes. The app redeems it with `POST /api/google/complete`, authenticated. The lookup matches the ticket hash **and** the caller's user id. Without this step, a user could start the flow, forward the consent URL to someone else, and have that person's Google account linked to their own Basal account. Another user's ticket answers 404 and is not consumed. Expired states and tickets are purged hourly.
- **Consent URL:** `access_type=offline`, `prompt=consent` (always returns a refresh token), `include_granted_scopes=true`.
- **Redirect URI:** `{PUBLIC_URL}/api/google/callback`.
- **Scopes:** `https://www.googleapis.com/auth/googlehealth.{activity_and_fitness,health_metrics_and_measurements,sleep}.readonly`.
- **Linking check:** the account is only marked connected after `GET /v4/users/me/identity` succeeds. A 400 `ACCOUNT_NOT_LINKED` sets status `account_not_linked` and `complete` answers 400 with `reason: account_not_linked`.
- **Partial consent:** granted scopes are read from the token response (the callback's `scope` parameter is the fallback). Missing ones go to `missing_scopes`, and their data types are skipped. If none of the three is granted, `complete` answers 400 with `reason: missing_scopes`.
- **Link generation:** `users.google_generation` goes up on every link and disconnect. A sync run records it at start, and every write it makes (data, tokens, scopes, status, sync result) requires it to still match. A run that overlaps a relink or disconnect therefore ends without writing. A sync requested while one runs is queued and starts when that run ends, so a relink mid-run still gets its own backfill.
- **Account switch:** `users.last_health_user_id` survives disconnects. Linking a different Google Health user than the last one deletes all synced rows first, so two people's data never mix.
- **Token storage:** access and refresh tokens are encrypted with AES-256-GCM (key `TOKEN_ENCRYPTION_KEY`, a random 12-byte nonce stored in front of the ciphertext). They are never logged.
- **Refresh:** on demand, when the access token has less than 60 s left. A refresh that returns `invalid_grant` sets `needs_reauth` and stops syncing that user.
- **Disconnect:** best-effort `POST https://oauth2.googleapis.com/revoke`, then delete the tokens. `delete_data=true` also deletes every synced row for the user.

## Sync engine (`backend/src/sync/`)

Google offers no change feed and no "updated since" filter, so Basal re-reads a sliding window of recent days on every run and upserts what it gets. All reads use the **reconciled stream** (`:reconcile`) or rollups with the default `all-sources` family. This matches what the Google Health app shows.

| Data | Google call | Incremental window | Backfill on connect | Stored in |
|---|---|---|---|---|
| Resting HR, HRV, SpO2, breathing rate, skin temp | `GET dataTypes/{t}/dataPoints:reconcile`, filter `{t}.date >= "D-7"` | 7 days | 90 days | `daily_metrics` |
| Daily steps, distance | `POST dataTypes/{steps,distance}/dataPoints:dailyRollUp`, `windowSizeDays: 1`, ranges of at most 90 days | 7 days | 90 days | `daily_metrics` |
| Hourly steps | `GET dataTypes/steps/dataPoints:reconcile`, civil filter on `steps.interval.civil_start_time`, `pageSize=10000`, summed by civil hour | 2 days | 7 days | `hourly_steps` |
| Heart rate | `POST dataTypes/heart-rate/dataPoints:rollUp`, `windowSize: "300s"`, at most 14 days per call | 48 h | 7 days | `heart_rate_5min` |
| Sleep | `GET dataTypes/sleep/dataPoints:reconcile`, filter `sleep.interval.civil_end_time >= "D-3"`, `pageSize=25`, paged | 3 days, plus any session still `processed=false` | 90 days | `sleep_sessions`, `sleep_segments` |

- `D` is the UTC date plus one day, so the window always covers the user's local "today" whatever their timezone.
- **Schedule:** a tokio task wakes every `SYNC_INTERVAL_SECS` (default 1800) and syncs connected users one at a time. `POST /api/sync` queues a user immediately. An in-memory map ensures each user has at most one sync running; a request while busy queues one rerun.
- **Paging:** every paged read follows `nextPageToken` for at most 200 pages.
- **Rate:** Google allows 300 requests per minute per user. The client keeps at least 250 ms between requests for one user.
- **Retries:** 429, 503 and 504 are retried up to 3 times with exponential backoff plus jitter (1 s, 4 s, 16 s). After that the run stops with `last_sync_error = rate_limited | google_unavailable`.
  - A 403 `MISSING_OAUTH_SCOPE` adds the scope to `missing_scopes` and the run continues.
  - A 401 refreshes once and retries the request.
- **Writes:** each data type's window is written in one transaction.
  - Daily rows upsert on `(user_id, metric, date)`.
  - Hourly steps and segments are delete-then-insert for the window or session.
  - Sleep sessions upsert by Google's `dataPointName`.
- **Backfill** runs as the first sync after connecting. `backfill_complete` becomes true once the 90-day import finishes.
- **Webhooks (v2):** Google can push change notifications. They require a public HTTPS endpoint, a service account and ECDSA signature checks, so v1 polls only.
- **Isolation:** the HTTP client sits behind a `HealthApi` trait (`sync/google.rs`). Tests use `sync::stub::StubHealthApi` with canned responses. JSON parsing is tested against fixture files in `backend/tests/fixtures/google/` that copy Google's documented shapes. int64 values arrive as JSON strings.

## Data model

`users` also carries `google_generation` and `last_health_user_id` (see the OAuth flow). Every table is `STRICT`, and every row is scoped by `user_id` (FK → `users`, `ON DELETE CASCADE`). Times are Unix seconds (UTC) with the event's UTC offset in seconds kept alongside, so the API can return local wall times.

| Table | Key | Columns |
|---|---|---|
| `google_connections` | `user_id` | `health_user_id`, `refresh_token_enc` BLOB, `access_token_enc` BLOB, `access_expires_at`, `refresh_expires_at` NULL, `granted_scopes`, `status` (`connected`, `needs_reauth`, `account_not_linked`), `connected_at`, `last_sync_at`, `last_sync_error`, `backfill_complete`, `utc_offset_s` (latest seen; used to place heart-rate buckets on civil dates) |
| `oauth_states` | `state_hash` | `user_id`, `expires_at` |
| `oauth_tickets` | `ticket_hash` | `user_id`, `code_enc` BLOB, `scope`, `expires_at` |
| `user_settings` | `user_id` | `step_goal` (default 8000) |
| `daily_metrics` | `(user_id, metric, date)` | `value` REAL. `metric` ∈ `steps, distance, resting_hr, hrv, spo2, breathing_rate, skin_temp` |
| `hourly_steps` | `(user_id, date, hour)` | `steps` |
| `heart_rate_5min` | `(user_id, start_utc)` | `utc_offset_s`, `date`, `avg`, `min`, `max` |
| `sleep_sessions` | `(user_id, id)` | `date` (civil end date), `start_utc`, `start_offset_s`, `end_utc`, `end_offset_s`, `kind`, `is_main`, `processed`, `in_bed_min`, `asleep_min`, `awake_min`, `minutes_to_fall_asleep` |
| `sleep_segments` | `(user_id, session_id, start_utc)` | `end_utc`, `stage` |

Scores, typical ranges and observed ranges are never stored. They are derived on read (see `docs/scores.md`).

## Configuration

| Var | Default | Notes |
|---|---|---|
| `ADDR` | `127.0.0.1:3310` | Keep it on loopback behind Caddy |
| `DATABASE_PATH` | `./data/basal.db` | |
| `COOKIE_SECURE` | `true` | |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `PUBLIC_URL`, `TOKEN_ENCRYPTION_KEY` | unset | All or none. If some but not all are set, startup fails. If none are set, the Google endpoints answer 503 and `GET /api/connection` returns `not_configured`. `TOKEN_ENCRYPTION_KEY` is 32 random bytes in base64 (`openssl rand -base64 32`). Keep it apart from database backups |
| `GOOGLE_AUTH_URL`, `GOOGLE_TOKEN_URL`, `GOOGLE_REVOKE_URL`, `GOOGLE_API_BASE` | Google's | Test/dev only: point the real client at the fake Google (`make e2e`) |
| `SYNC_INTERVAL_SECS` | `1800` | Minimum 300 |

Self-host setup: `docs/google-health-setup.md`.
