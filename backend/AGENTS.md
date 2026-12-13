# Backend (Rust 2024, axum 0.8, SQLite)

Basal's server: syncs Google Health data into SQLite and serves JSON read models to the Flutter app. Contract: `../docs/openapi.yaml`. Design: `../docs/architecture.md`. Score maths: `../docs/scores.md`.

Run from the repo root: `make dev-be` (127.0.0.1:3310), `make test`, `make check`, `make fmt`, `make e2e`. Those also run the Flutter side; for backend only, run `cargo test`, `cargo fmt --check` and `cargo clippy --all-targets -- -D warnings` in `backend/`.

## Layout
- `src/main.rs`: clap CLI dispatch (no args = `serve`), tracing (`RUST_LOG`, default `info,tower_http=debug`), config, DB, hourly purge task (sessions + OAuth states), sync scheduler, graceful shutdown.
- `src/app.rs`: `build_app` router. Every route is under `/api`; anything else is a JSON 404. No static files, no CORS.
- Core: `config.rs`, `db.rs`, `migrations.rs`, `error.rs`, `json.rs` (`ApiJson`), `state.rs` (`AppState { db, config, login_limiter, google }`; `google` is `None` when Google is not configured).
- Auth: `auth.rs` (cookie login, `POST /api/auth/token`, logout, me, `AuthUser`, `bearer()`), `session.rs`, `password.rs`, `users.rs`, `rate_limit.rs`, `csrf.rs`, `cli.rs`.
- Google link: `connection.rs` (connect, callback, complete, disconnect, `GET /api/connection`, `POST /api/sync`), `crypto.rs` (AES-256-GCM for tokens and parked OAuth codes at rest).
- Sync: `sync/mod.rs` (`Engine`: single-flight per user with one queued rerun, scheduler, `Fetcher` with pacing/retries/refresh and `all_pages` (≤ 200 pages), `Run` with per-type windows), `sync/google.rs` (`HealthApi` trait, `GoogleClient` over reqwest+rustls, wire parsing, error mapping, request builders), `sync/store.rs` (all SQL for connections and synced rows), `sync/stub.rs` (test-only `StubHealthApi` and `sample()` data).
- Reads: `read.rs` (`/api/today`, `/api/sleep`, `/api/steps`, `/api/heart-rate`, `/api/series/{metric}`), `scores.rs` (pure baseline and score functions), `settings.rs`, `civil.rs` (dates, RFC 3339 with stored offsets).
- Tests: in-crate via `src/test_util.rs`. `tests/log_hygiene.rs` (own binary on purpose: tracing callsite caching races). `tests/e2e_google.rs` + `tests/support/fake_google.rs` (fake Google over real HTTP). `tests/fixtures/google/*.json`: Google's documented response shapes, parsed in `sync/google.rs` tests.
- `examples/fake_google.rs`: the same fake as a binary for `../e2e/run.sh`.

## Adding things
- **Route**: add to `api_routes()` in `app.rs` with the full `/api/...` path, above the catch-alls and the CSRF layer. Update `docs/openapi.yaml` first.
- **Handler errors**: return `Result<_, AppError>`. Bodies are always `{ "error": string }`. `NotFound`/`BadRequest(msg)` show their message. `Unauthorized`, `InvalidCredentials`, `Forbidden`, `UnsupportedMediaType`, `TooManyRequests`, `GoogleNotConfigured` (503) have fixed messages. `Db`/`Internal` log the detail and answer a generic 500. Take bodies with `ApiJson<T>`, query strings with `Query<HashMap<String, String>>` and validate by hand (axum's `Query<T>` rejections are not JSON).
- **DB access**: `db::with_conn(&state.db, |conn| ...)`. Scope every query by `user.id`.
- **Schema change**: add `migrations/NNNN_name.sql` (STRICT, `user_id` FK with `ON DELETE CASCADE`) and append it to `MIGRATIONS`. Append only.
- **Config**: add a field to `Config` and read it in `from_lookup` via `get` (never `std::env`). Empty = unset.
- **A synced data type**:
  1. `sync/google.rs`: a trait method (one request = one page), the `GoogleClient` impl, a pure `parse_*` and a fixture in `tests/fixtures/google/` with a parsing test. Pass the data type's `Scope` to `get`/`post` so a 403 maps to `MissingScope`.
  2. `sync/stub.rs`: implement it on `StubHealthApi` (and add to `sample()` if reads use it).
  3. `sync/store.rs`: a write that goes through `write()` (one transaction, skipped if no longer connected).
  4. `sync/mod.rs`: a step in the matching `Run` scope method, with backfill/incremental windows, paging via `fetch.all_pages`, rollup ranges chunked to Google's limits.
  5. `tests/support/fake_google.rs`: serve it, so the e2e test covers the real client.
  6. If it adds a metric: the `daily_metrics.metric` CHECK (new migration), `scores::floor`, `read.rs` metric lists, the spec enums.

## Auth
- **Protect a route**: take `auth::AuthUser`. Bearer header wins over the cookie (a bad bearer never falls back). `/api/healthz` and `/api/google/callback` are public.
- **Tokens**: `POST /api/auth/token` returns `{ token, user }`, same rate limit and session table as cookie login (30-day sliding). Session tokens are 32 random bytes base64url; only SHA-256 is stored.
- **CSRF** (`csrf::check`, non-GET `/api`): skipped when an `Authorization: Bearer` header is present. Otherwise Origin must match Host, `Sec-Fetch-Site` must be same-origin/none, bodies must be JSON.
- **CLI**: `basal create-user <email>` / `set-password <email>`, password from TTY or `--password-stdin`.

## Google and sync
- **OAuth**: `connect` stores SHA-256 of a 32-byte state (10 min, single use). The public `callback` links nothing: it consumes the state and parks the encrypted code behind a ticket (`oauth_tickets`, SHA-256 only, 10 min) for the state's user, then 302s to `basal://oauth?status=pending&ticket=...` (errors: `?status=error&reason=denied|invalid_state|exchange_failed`). `POST /api/google/complete {ticket}` (authenticated) consumes the ticket only if it belongs to the caller (else 404 `reason: invalid_state`, untouched), exchanges the code, requires a refresh token and at least one of the three scopes, calls identity, stores tokens encrypted and `engine.trigger(user)`s the backfill. Failures: 400 with `reason` (`account_not_linked` also records that status). This two-step flow is the account-linking CSRF guard: never link from the callback. States and tickets are purged hourly.
- **Link generation**: `users.google_generation` is bumped by `store::save_connection` and `store::delete_connection`. A run captures it in `store::Link`; every run-side write (`write()`, `save_tokens`, `set_granted`, `set_status`, `finish_run`) requires it to match, so a run that overlaps a relink or disconnect ends without writing. `trigger` while busy queues one rerun (`Engine::running` maps user → pending).
- **Account switch**: `users.last_health_user_id` survives disconnects; linking a different Google Health user deletes all synced rows first.
- **Connection status**: no row = `disconnected`; row `status` ∈ `connected`, `needs_reauth`, `account_not_linked`; no Google config = `not_configured`. `missing_scopes` = the three minus `granted_scopes`; a 403 `MISSING_OAUTH_SCOPE` mid-sync removes that scope and skips its data types from then on.
- **Fetcher rules**: ≥ `Tuning::pacing` (250 ms) between requests per user; refresh when the access token has < 60 s left; a 401 refreshes once and retries; 429/503/504 retry 3 times (1 s, 4 s, 16 s + up to 25% jitter); `invalid_grant` → `needs_reauth`. Final errors set `last_sync_error` (`rate_limited`, `google_unavailable`, `network`, `unknown`).
- **Windows** (`D` = UTC date + 1): daily vitals and daily rollups 90 d backfill / 7 d (rollups chunked to ≤ 90 days); hourly steps 7 / 2 d; heart rate 7 d / 48 h in ≤ 14-day rollUp chunks; sleep 90 / 3 d plus back to the oldest `processed = false` session (≤ 30 d). Sessions in the window that Google no longer returns are deleted.
- **Heart-rate rollups carry no offset**: buckets get `google_connections.utc_offset_s`, the latest offset seen in steps or sleep.
- **Tests**: `test_util::test_app_google(stub)` wires a `StubHealthApi` with ~1 ms pacing/backoff (`test_app_google_tuned` to choose). `app.link(&token)` runs connect + callback + complete; `app.connect(&token)` also waits for the backfill; `app.stub().block(kind)` holds the next call of a kind open (stage races); `app.stub().call_times()` gives per-call timestamps; `app.engine().sync_now(user)` runs a sync inline; `app.stub().fail(kind, err)` queues errors; `stub::sample(today, days)` gives known data (values in its doc comment).

## Config
`ADDR` (127.0.0.1:3310), `DATABASE_PATH` (`./data/basal.db`), `COOKIE_SECURE` (`true`; exactly `true`/`false`), `SYNC_INTERVAL_SECS` (1800, min 300), and the all-or-none Google group: `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `PUBLIC_URL` (https origin, no path or trailing slash; http only for 127.0.0.1/localhost), `TOKEN_ENCRYPTION_KEY` (base64 of exactly 32 bytes). Partial group or bad values stop startup.

Test/dev only: `GOOGLE_AUTH_URL`, `GOOGLE_TOKEN_URL`, `GOOGLE_REVOKE_URL`, `GOOGLE_API_BASE` (defaults: Google's endpoints, API base `https://health.googleapis.com/v4`). They point the real client at the fake Google.

## End-to-end
- `cargo test --test e2e_google`: fake Google on a random port at UTC+05:30 with one 401 and one 429 injected, the real server and real `GoogleClient` over HTTP, full connect → callback → complete → sync → reads, plus an idempotent second sync. Takes several seconds (real 250 ms pacing and 1 s backoff).
- `make e2e` (`../e2e/run.sh`): builds `basal` and the `fake_google` example, starts fake Google on 127.0.0.1:3399 and the backend on 127.0.0.1:3398 with a temp DB, creates `e2e@basal.test` / `e2e-password-123`, then runs `flutter test test_e2e` in `mobile/` (skipped if it has no tests).
- The fake's seed is documented at the top of `tests/support/fake_google.rs`: "today" is always the current UTC date, used as a civil date in the fake's offset (`--utc-offset-secs`, default 0; `--faults` injects the 401/429). It rejects dailyRollUp over 90 days and heart-rate rollUp over 14 days. Change seed and assertions together.

## Gotchas
- Never log tokens, codes, cookies or passwords. The request span logs the path only (query strings carry OAuth `code`/`state`); `tests/log_hygiene.rs` checks it. `TokenGrant` and `GoogleConfig` have redacting `Debug`; `GoogleError` carries status and reason only.
- Google JSON: int64 as strings (use `flex_i64`/`flex_f64`); kebab-case types in paths, snake_case in filters; civil dates in bodies as plain numbers (never zero-padded); offsets as `"-14400s"`.
- Scores and baselines are derived on read; never store them. Every number in `docs/scores.md` is pinned in `scores.rs` tests.
- A sleep belongs to the civil date it ends on; the main sleep is Google's flag, else the longest. A stage sleep with `processed = false` or no segments is scored with classic weights.
- `DATABASE_PATH=:memory:` uses one pooled connection.
- `argon2` builds at `opt-level = 3` in dev; unoptimized hashing makes auth tests crawl.
- `basal` and `3310` are template tokens; write them literally.
