//! The sync engine: copies recent Google Health data into SQLite.
//!
//! Google has no change feed, so every run re-reads a sliding window per data type and
//! upserts it (see the table in `docs/architecture.md`). Runs are single-flight per user
//! (`Engine::running`; a trigger while busy queues one rerun), requests for one user are at
//! least `Tuning::pacing` apart, 429/503/504 are retried with `Tuning::backoff`, and a 401
//! refreshes the access token once. A run belongs to one link generation (`store::Link`): a
//! relink or disconnect mid-run makes its remaining writes no-ops.

pub mod google;
pub mod store;
#[cfg(test)]
pub mod stub;

use std::{
    collections::{BTreeMap, HashMap},
    future::Future,
    sync::{Arc, Mutex, PoisonError},
    time::Duration,
};

use chrono::{Days, NaiveDate};
use deadpool_sqlite::Pool;
use tokio::time::Instant;

use crate::{
    civil,
    config::GoogleConfig,
    crypto,
    db::{self, DbError},
    session::unix_now,
};
use google::{DailyType, GoogleError, HealthApi, Page, RollupType, Scope};
use store::Link;

/// Refresh the access token when it has less than this left.
const REFRESH_MARGIN_SECS: i64 = 60;
const DAY_SECS: i64 = 86_400;
/// Google caps heart-rate rollUp ranges at 14 days.
const HR_CHUNK_SECS: i64 = 14 * DAY_SECS;
/// Google caps (daily) rollup ranges at 90 days for the other types.
const ROLLUP_CHUNK_DAYS: u64 = 90;
/// Do not keep re-reading an old session that never finishes processing.
const UNPROCESSED_LOOKBACK_DAYS: u64 = 30;
/// Stop following `nextPageToken` after this many pages (a repeating token would loop forever).
const MAX_PAGES: usize = 200;

/// Windows in days (backfill, incremental), per the architecture table.
const DAILY_DAYS: (u64, u64) = (90, 7);
const HOURLY_DAYS: (u64, u64) = (7, 2);
const SLEEP_DAYS: (u64, u64) = (90, 3);
const HR_SECS: (i64, i64) = (7 * DAY_SECS, 2 * DAY_SECS);

#[derive(Clone, Debug)]
pub struct Tuning {
    /// Minimum gap between two Google requests for one user (Google allows 300/min/user).
    pub pacing: Duration,
    /// Waits before retry 1, 2 and 3 of a 429/503/504. Up to 25% jitter is added.
    pub backoff: [Duration; 3],
}

impl Default for Tuning {
    fn default() -> Self {
        Self {
            pacing: Duration::from_millis(250),
            backoff: [1, 4, 16].map(Duration::from_secs),
        }
    }
}

/// The Google side of the app state: OAuth client config, the API, and the sync runner.
pub struct Engine {
    pub cfg: GoogleConfig,
    pub api: Arc<dyn HealthApi>,
    db: Pool,
    tuning: Tuning,
    /// Users with a run in progress; `true` = another run was requested meanwhile.
    running: Mutex<HashMap<i64, bool>>,
}

/// Holds a user's single-flight slot. Released by `Engine::run_claimed` under the lock; the
/// `Drop` only matters if a run panics.
struct Slot {
    engine: Arc<Engine>,
    user: i64,
    released: bool,
}

impl Drop for Slot {
    fn drop(&mut self) {
        if !self.released {
            self.engine.running().remove(&self.user);
        }
    }
}

impl Engine {
    pub fn new(db: Pool, cfg: GoogleConfig, api: Arc<dyn HealthApi>, tuning: Tuning) -> Arc<Self> {
        Arc::new(Self {
            cfg,
            api,
            db,
            tuning,
            running: Mutex::default(),
        })
    }

    fn running(&self) -> std::sync::MutexGuard<'_, HashMap<i64, bool>> {
        self.running.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn is_syncing(&self, user: i64) -> bool {
        self.running().contains_key(&user)
    }

    /// Claims the slot, or marks a rerun as pending if a run holds it.
    fn claim(self: &Arc<Self>, user: i64) -> Option<Slot> {
        let mut running = self.running();
        match running.get_mut(&user) {
            Some(pending) => {
                *pending = true;
                None
            }
            None => {
                running.insert(user, false);
                Some(Slot {
                    engine: self.clone(),
                    user,
                    released: false,
                })
            }
        }
    }

    /// Runs until no rerun is pending, then frees the slot.
    async fn run_claimed(&self, mut slot: Slot) {
        loop {
            self.run(slot.user).await;
            let mut running = self.running();
            if running.get(&slot.user) == Some(&true) {
                running.insert(slot.user, false);
                continue;
            }
            running.remove(&slot.user);
            slot.released = true;
            return;
        }
    }

    /// Starts a sync in the background. `false` if one is already running for the user; that
    /// run is then followed by one more, so changes made meanwhile (a relink) are picked up.
    pub fn trigger(self: &Arc<Self>, user: i64) -> bool {
        let Some(slot) = self.claim(user) else {
            return false;
        };
        let engine = self.clone();
        tokio::spawn(async move { engine.run_claimed(slot).await });
        true
    }

    /// Runs a sync inline. `false` if one was already running (a rerun is queued instead).
    pub async fn sync_now(self: &Arc<Self>, user: i64) -> bool {
        let Some(slot) = self.claim(user) else {
            return false;
        };
        self.run_claimed(slot).await;
        true
    }

    /// Every `interval`, syncs each connected user in turn.
    pub fn spawn_scheduler(self: Arc<Self>, interval: Duration) {
        tokio::spawn(async move {
            let mut tick = tokio::time::interval(interval);
            tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
            loop {
                tick.tick().await;
                match db::with_conn(&self.db, |c| store::connected_users(c)).await {
                    Ok(users) => {
                        for user in users {
                            self.sync_now(user).await;
                        }
                    }
                    Err(e) => tracing::warn!(error = %e, "listing users to sync failed"),
                }
            }
        });
    }

    async fn run(&self, user: i64) {
        if let Err(e) = self.sync_user(user).await {
            tracing::error!(user, error = %e, "sync failed on the database");
        }
    }

    async fn sync_user(&self, user: i64) -> Result<(), DbError> {
        let Some(conn) = db::with_conn(&self.db, move |c| store::load_connection(c, user)).await?
        else {
            return Ok(());
        };
        if conn.status != store::CONNECTED {
            return Ok(());
        }
        let link = Link {
            user,
            generation: conn.generation,
        };
        let key = self.cfg.token_key;
        let (Ok(access), Ok(refresh)) = (
            crypto::decrypt_string(&key, &conn.access_token_enc),
            crypto::decrypt_string(&key, &conn.refresh_token_enc),
        ) else {
            // Wrong TOKEN_ENCRYPTION_KEY or a damaged row: the user must connect again.
            tracing::warn!(user, "stored google tokens do not decrypt");
            db::with_conn(&self.db, move |c| {
                store::set_status(c, link, store::NEEDS_REAUTH)
            })
            .await?;
            return Ok(());
        };
        let mut run = Run {
            fetch: Fetcher {
                api: self.api.clone(),
                db: self.db.clone(),
                tuning: self.tuning.clone(),
                key,
                link,
                access,
                access_expires_at: conn.access_expires_at,
                refresh,
                last_request: None,
            },
            granted: conn.granted,
            backfill: !conn.backfill_complete,
            offset: (0, conn.utc_offset_s),
            now: unix_now(),
        };
        let outcome = run.all().await;
        let offset = run.offset.1;
        let now = unix_now();
        let backfill = run.backfill;
        db::with_conn(&self.db, move |c| match outcome {
            Ok(()) => store::finish_run(c, link, Ok((now, backfill)), offset),
            Err(RunError::Disconnected) => Ok(()),
            Err(RunError::Db(e)) => {
                tracing::error!(user, error = %e, "sync write failed");
                store::finish_run(c, link, Err("unknown"), offset)
            }
            Err(RunError::Google(e)) => {
                tracing::warn!(user, error = %e, "sync stopped");
                match e {
                    GoogleError::InvalidGrant => store::set_status(c, link, store::NEEDS_REAUTH),
                    GoogleError::AccountNotLinked => {
                        store::set_status(c, link, store::ACCOUNT_NOT_LINKED)
                    }
                    other => store::finish_run(c, link, Err(error_code(&other)), offset),
                }
            }
        })
        .await
    }
}

/// `last_sync_error` values (see `Connection.last_sync_error` in the spec).
fn error_code(e: &GoogleError) -> &'static str {
    match e {
        GoogleError::RateLimited => "rate_limited",
        GoogleError::Unavailable => "google_unavailable",
        GoogleError::Network(_) => "network",
        _ => "unknown",
    }
}

#[derive(Debug)]
enum RunError {
    Google(GoogleError),
    Db(DbError),
    /// The user disconnected or relinked mid-run; stop quietly.
    Disconnected,
}

impl From<DbError> for RunError {
    fn from(e: DbError) -> Self {
        Self::Db(e)
    }
}

impl From<GoogleError> for RunError {
    fn from(e: GoogleError) -> Self {
        Self::Google(e)
    }
}

/// Makes requests for one user: tokens, pacing, retries.
struct Fetcher {
    api: Arc<dyn HealthApi>,
    db: Pool,
    tuning: Tuning,
    key: crypto::Key,
    link: Link,
    access: String,
    access_expires_at: i64,
    refresh: String,
    last_request: Option<Instant>,
}

impl Fetcher {
    async fn pace(&mut self) {
        if let Some(last) = self.last_request {
            tokio::time::sleep_until(last + self.tuning.pacing).await;
        }
        self.last_request = Some(Instant::now());
    }

    async fn refresh_access(&mut self) -> Result<(), RunError> {
        self.pace().await;
        let grant = self.api.refresh(&self.refresh).await?;
        let now = unix_now();
        let encrypt = |s: &str| {
            crypto::encrypt(&self.key, s.as_bytes())
                .map_err(|e| RunError::Db(DbError::Interact(e.to_string())))
        };
        let access_enc = encrypt(&grant.access_token)?;
        let refresh_enc = grant.refresh_token.as_deref().map(encrypt).transpose()?;
        let refresh_expires = grant.refresh_token_expires_in.map(|s| now + s);
        let expires_at = now + grant.expires_in;
        let link = self.link;
        db::with_conn(&self.db, move |c| {
            store::save_tokens(
                c,
                link,
                &access_enc,
                expires_at,
                refresh_enc.as_deref().map(|e| (e, refresh_expires)),
            )
        })
        .await?;
        self.access = grant.access_token;
        self.access_expires_at = expires_at;
        if let Some(r) = grant.refresh_token {
            self.refresh = r;
        }
        Ok(())
    }

    fn backoff(&self, attempt: usize) -> Duration {
        let base = self.tuning.backoff[attempt];
        let mut b = [0u8; 2];
        let jitter = match getrandom::fill(&mut b) {
            Ok(()) => base.mul_f64(f64::from(u16::from_le_bytes(b)) / f64::from(u16::MAX) / 4.0),
            Err(_) => Duration::ZERO,
        };
        base + jitter
    }

    /// One logical request: `call(api, access_token)`, with refresh and retries around it.
    async fn call<T, F, Fut>(&mut self, call: F) -> Result<T, RunError>
    where
        F: Fn(Arc<dyn HealthApi>, String) -> Fut,
        Fut: Future<Output = Result<T, GoogleError>>,
    {
        let mut refreshed = false;
        let mut attempt = 0;
        loop {
            if self.access_expires_at - unix_now() < REFRESH_MARGIN_SECS && !refreshed {
                self.refresh_access().await?;
                refreshed = true;
            }
            self.pace().await;
            match call(self.api.clone(), self.access.clone()).await {
                Ok(v) => return Ok(v),
                Err(GoogleError::Unauthorized) if !refreshed => {
                    self.refresh_access().await?;
                    refreshed = true;
                }
                Err(GoogleError::RateLimited | GoogleError::Unavailable)
                    if attempt < self.tuning.backoff.len() =>
                {
                    tokio::time::sleep(self.backoff(attempt)).await;
                    attempt += 1;
                }
                Err(e) => return Err(e.into()),
            }
        }
    }

    /// Every page of a paged call: `call(api, access_token, page_token)`. At most `MAX_PAGES`.
    async fn all_pages<T, F, Fut>(&mut self, call: F) -> Result<Vec<T>, RunError>
    where
        F: Fn(Arc<dyn HealthApi>, String, Option<String>) -> Fut,
        Fut: Future<Output = Result<Page<T>, GoogleError>>,
    {
        let mut items = Vec::new();
        let mut page: Option<String> = None;
        for _ in 0..MAX_PAGES {
            let token = page.take();
            let res = self
                .call(|api, access| call(api, access, token.clone()))
                .await?;
            items.extend(res.items);
            match res.next_page_token {
                Some(next) => page = Some(next),
                None => return Ok(items),
            }
        }
        Err(GoogleError::Other(format!("more than {MAX_PAGES} pages")).into())
    }
}

/// `[from, to)` split into ranges of at most `days` days.
fn date_chunks(from: NaiveDate, to: NaiveDate, days: u64) -> Vec<(NaiveDate, NaiveDate)> {
    let mut out = Vec::new();
    let mut start = from;
    while start < to {
        let end = (start + Days::new(days)).min(to);
        out.push((start, end));
        start = end;
    }
    out
}

/// State of one sync run.
struct Run {
    fetch: Fetcher,
    granted: Vec<Scope>,
    backfill: bool,
    /// Latest `(end_utc, utc_offset_s)` seen; places heart-rate buckets on civil dates.
    offset: (i64, i32),
    now: i64,
}

impl Run {
    fn days(&self, (backfill, incremental): (u64, u64)) -> u64 {
        if self.backfill { backfill } else { incremental }
    }

    /// `D`: the UTC date plus one day, so the window covers local "today" in any timezone.
    fn d(&self) -> NaiveDate {
        civil::utc_today(self.now) + Days::new(1)
    }

    fn see_offset(&mut self, end_utc: i64, offset: i32) {
        if end_utc >= self.offset.0 {
            self.offset = (end_utc, offset);
        }
    }

    async fn all(&mut self) -> Result<(), RunError> {
        self.scoped(Scope::Sleep, Self::sleep).await?;
        self.scoped(Scope::Activity, Self::activity).await?;
        self.scoped(Scope::HealthMetrics, Self::health_metrics)
            .await?;
        Ok(())
    }

    /// Runs a scope's data types if the scope is granted. A 403 `MISSING_OAUTH_SCOPE` records
    /// the scope as missing and the run goes on with the other scopes.
    async fn scoped<F>(&mut self, scope: Scope, f: F) -> Result<(), RunError>
    where
        F: AsyncFnOnce(&mut Run) -> Result<(), RunError>,
    {
        if !self.granted.contains(&scope) {
            return Ok(());
        }
        match f(self).await {
            Err(RunError::Google(GoogleError::MissingScope(s))) => {
                self.granted.retain(|g| *g != s);
                let (link, granted) = (self.fetch.link, self.granted.clone());
                db::with_conn(&self.fetch.db, move |c| {
                    store::set_granted(c, link, &granted)
                })
                .await?;
                Ok(())
            }
            other => other,
        }
    }

    async fn write(
        &self,
        f: impl FnOnce(&mut rusqlite::Connection, Link) -> rusqlite::Result<bool> + Send + 'static,
    ) -> Result<(), RunError> {
        let link = self.fetch.link;
        if db::with_conn(&self.fetch.db, move |c| f(c, link)).await? {
            Ok(())
        } else {
            Err(RunError::Disconnected)
        }
    }

    async fn health_metrics(&mut self) -> Result<(), RunError> {
        let from = self.d() - Days::new(self.days(DAILY_DAYS));
        for t in DailyType::ALL {
            let values = self
                .fetch
                .all_pages(move |api, tok, page| async move {
                    api.daily(&tok, t, from, page.as_deref()).await
                })
                .await?;
            self.write(move |c, link| store::upsert_daily(c, link, t.metric(), &values))
                .await?;
        }
        self.heart_rate().await
    }

    async fn heart_rate(&mut self) -> Result<(), RunError> {
        let window = google::HEART_RATE_WINDOW_SECS;
        let end = (self.now / window + 1) * window;
        let start = end - if self.backfill { HR_SECS.0 } else { HR_SECS.1 };
        let mut buckets = Vec::new();
        let mut chunk_start = start;
        while chunk_start < end {
            let chunk_end = (chunk_start + HR_CHUNK_SECS).min(end);
            buckets.extend(
                self.fetch
                    .all_pages(move |api, tok, page| async move {
                        api.heart_rate(&tok, chunk_start, chunk_end, page.as_deref())
                            .await
                    })
                    .await?,
            );
            chunk_start = chunk_end;
        }
        let offset = self.offset.1;
        self.write(move |c, link| store::replace_heart_rate(c, link, start, end, &buckets, offset))
            .await
    }

    async fn activity(&mut self) -> Result<(), RunError> {
        let d = self.d();
        let to = d + Days::new(1);
        let from = d - Days::new(self.days(DAILY_DAYS));
        for t in [RollupType::Steps, RollupType::Distance] {
            let mut values = Vec::new();
            for (a, b) in date_chunks(from, to, ROLLUP_CHUNK_DAYS) {
                values.extend(
                    self.fetch
                        .all_pages(move |api, tok, page| async move {
                            api.daily_rollup(&tok, t, a, b, page.as_deref()).await
                        })
                        .await?,
                );
            }
            self.write(move |c, link| store::upsert_daily(c, link, t.metric(), &values))
                .await?;
        }

        let from = d - Days::new(self.days(HOURLY_DAYS));
        let intervals = self
            .fetch
            .all_pages(move |api, tok, page| async move {
                api.steps(&tok, from, to, page.as_deref()).await
            })
            .await?;
        let mut hours: BTreeMap<(NaiveDate, u32), i64> = BTreeMap::new();
        for s in intervals {
            *hours.entry((s.date, s.hour)).or_default() += s.count;
            self.see_offset(s.end_utc, s.utc_offset_s);
        }
        self.write(move |c, link| store::replace_hourly(c, link, from, to, &hours))
            .await
    }

    async fn sleep(&mut self) -> Result<(), RunError> {
        let d = self.d();
        let user = self.fetch.link.user;
        let mut from = d - Days::new(self.days(SLEEP_DAYS));
        let floor = d - Days::new(UNPROCESSED_LOOKBACK_DAYS);
        if let Some(u) = db::with_conn(&self.fetch.db, move |c| {
            store::earliest_unprocessed_sleep(c, user, floor)
        })
        .await?
        {
            from = from.min(u);
        }
        let records = self
            .fetch
            .all_pages(
                move |api, tok, page| async move { api.sleep(&tok, from, page.as_deref()).await },
            )
            .await?;
        for r in &records {
            self.see_offset(r.end_utc, r.end_offset_s);
        }
        self.write(move |c, link| store::replace_sleep(c, link, from, &records))
            .await
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::test_util::{TestApp, test_app_google};
    use stub::StubHealthApi;

    const PW: &str = "correct horse battery";
    const TABLES: [&str; 5] = [
        "daily_metrics",
        "hourly_steps",
        "heart_rate_5min",
        "sleep_sessions",
        "sleep_segments",
    ];

    fn sample_stub() -> StubHealthApi {
        let stub = StubHealthApi::default();
        *stub.data.lock().unwrap() = stub::sample(civil::utc_today(unix_now()), 40);
        stub
    }

    async fn setup(stub: StubHealthApi) -> (TestApp, String, i64) {
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = app.user_id(&token).await;
        app.connect(&token).await;
        (app, token, user)
    }

    async fn counts(app: &TestApp, user: i64) -> Vec<i64> {
        let mut out = vec![];
        for t in TABLES {
            out.push(app.rows(t, user).await);
        }
        out
    }

    async fn conn(app: &TestApp, token: &str) -> serde_json::Value {
        app.get_auth("/api/connection", token).await.json()
    }

    #[tokio::test]
    async fn backfill_writes_rows_and_resync_is_idempotent() {
        let (app, _token, user) = setup(sample_stub()).await;
        let first = counts(&app, user).await;
        // 40 days x 5 vitals + 40 x (steps, distance); 3 days x 14 hours; 6 HR buckets;
        // 41 sessions (one nap) with 4 segments each on the 40 main sleeps.
        assert_eq!(first, vec![40 * 7, 3 * 14, 6, 41, 160]);
        // The 91-day backfill rollup is split into 90 + 1 days, for steps and distance.
        assert_eq!(app.stub().calls("rollup"), 4);
        assert!(app.engine().sync_now(user).await);
        assert_eq!(counts(&app, user).await, first);
        // Paged reads followed the token: daily and sleep are served in two pages.
        assert!(app.stub().calls("sleep") >= 4);
    }

    #[tokio::test]
    async fn backfill_then_incremental_windows() {
        let stub = sample_stub();
        // 120 days of data: backfill takes 90 (+1 for D), incremental only re-reads 7.
        *stub.data.lock().unwrap() = stub::sample(civil::utc_today(unix_now()), 120);
        let (app, _token, user) = setup(stub).await;
        let n = app.rows("daily_metrics", user).await;
        assert!((90 * 7..=91 * 7).contains(&n), "{n}");
    }

    #[tokio::test]
    async fn invalid_grant_needs_reauth() {
        let (app, token, user) = setup(sample_stub()).await;
        db::with_conn(&app.state.db, |c| {
            c.execute("UPDATE google_connections SET access_expires_at = 0", [])
        })
        .await
        .unwrap();
        app.stub().fail("refresh", GoogleError::InvalidGrant);
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["status"], "needs_reauth");
        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(res.status, 400);
        // The scheduler skips it too.
        let users = db::with_conn(&app.state.db, |c| store::connected_users(c))
            .await
            .unwrap();
        assert!(users.is_empty());
    }

    #[tokio::test]
    async fn expiring_access_token_is_refreshed_first() {
        let (app, token, user) = setup(sample_stub()).await;
        db::with_conn(&app.state.db, |c| {
            c.execute("UPDATE google_connections SET access_expires_at = 0", [])
        })
        .await
        .unwrap();
        app.engine().sync_now(user).await;
        assert_eq!(app.stub().calls("refresh"), 1);
        assert_eq!(conn(&app, &token).await["last_sync_error"], json!(null));
        let exp: i64 = db::with_conn(&app.state.db, |c| {
            c.query_row(
                "SELECT access_expires_at FROM google_connections",
                [],
                |r| r.get(0),
            )
        })
        .await
        .unwrap();
        assert!(exp > unix_now() + 3000);
    }

    #[tokio::test]
    async fn unauthorized_refreshes_once_and_retries() {
        let (app, token, user) = setup(sample_stub()).await;
        app.stub().fail("daily", GoogleError::Unauthorized);
        app.engine().sync_now(user).await;
        assert_eq!(app.stub().calls("refresh"), 1);
        assert_eq!(conn(&app, &token).await["last_sync_error"], json!(null));

        // A second 401 right after the refresh stops the run.
        app.stub().fail("daily", GoogleError::Unauthorized);
        app.stub().fail("daily", GoogleError::Unauthorized);
        app.engine().sync_now(user).await;
        assert_eq!(app.stub().calls("refresh"), 2);
        assert_eq!(conn(&app, &token).await["last_sync_error"], "unknown");
    }

    #[tokio::test]
    async fn rate_limits_are_retried_three_times() {
        let (app, token, user) = setup(sample_stub()).await;
        for _ in 0..3 {
            app.stub().fail("sleep", GoogleError::RateLimited);
        }
        let before = app.stub().calls("sleep");
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["last_sync_error"], json!(null));
        assert!(app.stub().calls("sleep") >= before + 4);

        for _ in 0..4 {
            app.stub().fail("sleep", GoogleError::RateLimited);
        }
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["last_sync_error"], "rate_limited");

        for _ in 0..4 {
            app.stub().fail("rollup", GoogleError::Unavailable);
        }
        app.engine().sync_now(user).await;
        assert_eq!(
            conn(&app, &token).await["last_sync_error"],
            "google_unavailable"
        );

        app.stub()
            .fail("steps", GoogleError::Network("reset".into()));
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["last_sync_error"], "network");

        // The next good run clears it.
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["last_sync_error"], json!(null));
    }

    #[tokio::test]
    async fn account_unlinked_mid_sync() {
        let (app, token, user) = setup(sample_stub()).await;
        app.stub().fail("sleep", GoogleError::AccountNotLinked);
        app.engine().sync_now(user).await;
        assert_eq!(conn(&app, &token).await["status"], "account_not_linked");
    }

    #[tokio::test]
    async fn missing_scope_mid_sync_skips_only_that_scope() {
        let stub = sample_stub();
        stub.fail("daily", GoogleError::MissingScope(Scope::HealthMetrics));
        let (app, token, user) = setup(stub).await;
        let c = conn(&app, &token).await;
        assert_eq!(c["missing_scopes"], json!(["health_metrics"]));
        assert_eq!(c["last_sync_error"], json!(null));
        assert_eq!(c["backfill_complete"], true);
        assert_eq!(app.rows("sleep_sessions", user).await, 41);
        assert_eq!(app.rows("heart_rate_5min", user).await, 0);
        // Later runs no longer ask for it.
        let daily_calls = app.stub().calls("daily");
        app.engine().sync_now(user).await;
        assert_eq!(app.stub().calls("daily"), daily_calls);
    }

    #[tokio::test]
    async fn unprocessed_sleep_widens_the_window_and_is_updated() {
        let stub = sample_stub();
        let today = civil::utc_today(unix_now());
        let old = today - Days::new(10);
        stub.data.lock().unwrap().sleep.iter_mut().for_each(|s| {
            if s.date == old {
                s.processed = false;
            }
        });
        let (app, _token, user) = setup(stub).await;
        // Google finishes processing and edits that session.
        stub_edit(&app, old, |s| {
            s.processed = true;
            s.asleep_min = 400;
        });
        app.engine().sync_now(user).await;
        let (processed, asleep): (bool, i64) = db::with_conn(&app.state.db, move |c| {
            c.query_row(
                "SELECT processed, asleep_min FROM sleep_sessions WHERE date = ?1 AND is_main = 1",
                [old.to_string()],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
        })
        .await
        .unwrap();
        assert_eq!((processed, asleep), (true, 400));
    }

    fn stub_edit(app: &TestApp, date: NaiveDate, f: impl Fn(&mut google::SleepRecord)) {
        for s in app.stub().data.lock().unwrap().sleep.iter_mut() {
            if s.date == date && s.is_main {
                f(s);
            }
        }
    }

    #[tokio::test]
    async fn sessions_deleted_at_google_are_removed_in_the_window() {
        let (app, _token, user) = setup(sample_stub()).await;
        let today = civil::utc_today(unix_now());
        app.stub()
            .data
            .lock()
            .unwrap()
            .sleep
            .retain(|s| s.is_main || s.date != today);
        app.engine().sync_now(user).await;
        assert_eq!(app.rows("sleep_sessions", user).await, 40);
    }

    #[tokio::test]
    async fn disconnect_during_a_run_writes_nothing_more() {
        let stub = sample_stub();
        let gate = stub.block("daily");
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = app.user_id(&token).await;
        app.link(&token).await;
        gate.entered.notified().await;
        // Mid-run: sleep and activity rows are in, vitals are being fetched.
        assert!(app.rows("sleep_sessions", user).await > 0);
        let res = app
            .bearer(
                "DELETE",
                "/api/google/connection?delete_data=true",
                &token,
                None,
            )
            .await;
        assert_eq!(res.status, 204);
        gate.release.notify_one();
        app.wait_idle(user).await;
        assert_eq!(counts(&app, user).await, vec![0; 5]);
        assert_eq!(conn(&app, &token).await["status"], "disconnected");
    }

    #[tokio::test]
    async fn relink_with_an_extra_scope_mid_run_gets_its_backfill() {
        let stub = sample_stub();
        *stub.scope.lock().unwrap() = Scope::Sleep.url().into();
        let gate = stub.block("sleep");
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = app.user_id(&token).await;
        app.link(&token).await;
        gate.entered.notified().await;

        // The user reconnects granting everything while the first backfill still runs.
        *app.stub().scope.lock().unwrap() = stub::ALL_SCOPES.into();
        app.link(&token).await;
        gate.release.notify_one();
        app.wait_idle(user).await;

        let c = conn(&app, &token).await;
        assert_eq!(c["missing_scopes"], json!([]));
        assert_eq!(c["backfill_complete"], true);
        // The rerun is a full backfill for the new scopes: all 40 sample days.
        assert_eq!(app.rows("daily_metrics", user).await, 40 * 7);
        assert_eq!(app.rows("sleep_sessions", user).await, 41);
    }

    #[tokio::test]
    async fn account_switch_mid_run_leaves_no_rows_of_the_old_account() {
        let stub = sample_stub();
        let gate = stub.block("daily");
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = app.user_id(&token).await;
        app.link(&token).await;
        gate.entered.notified().await;

        *app.stub().health_user_id.lock().unwrap() = "222".into();
        *app.stub().data.lock().unwrap() = stub::StubData::default();
        app.link(&token).await;
        gate.release.notify_one();
        app.wait_idle(user).await;

        assert_eq!(counts(&app, user).await, vec![0; 5]);
        assert_eq!(conn(&app, &token).await["status"], "connected");
    }

    #[tokio::test]
    async fn trigger_while_busy_queues_one_rerun() {
        let stub = sample_stub();
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = app.user_id(&token).await;
        app.connect(&token).await;
        let gate = app.stub().block("sleep");
        assert!(app.engine().trigger(user));
        gate.entered.notified().await;
        assert!(!app.engine().trigger(user));
        assert!(!app.engine().trigger(user), "still only one rerun");
        // One heart-rate call per run: the held run's and exactly one rerun's.
        let before = app.stub().calls("heart_rate");
        gate.release.notify_one();
        app.wait_idle(user).await;
        assert_eq!(app.stub().calls("heart_rate"), before + 2);
    }

    #[tokio::test]
    async fn requests_are_paced_per_gap() {
        let pacing = Duration::from_millis(15);
        let app = crate::test_util::test_app_google_tuned(
            sample_stub(),
            Tuning {
                pacing,
                backoff: [Duration::from_millis(1); 3],
            },
        )
        .await;
        let token = app.token("a@example.com", PW).await;
        app.connect(&token).await;
        // The first two calls (exchange, identity) come from the complete handler.
        let times = app.stub().call_times();
        let run = &times[2..];
        assert!(run.len() >= 15, "{}", run.len());
        for w in run.windows(2) {
            let gap = w[1] - w[0];
            assert!(gap + Duration::from_millis(1) >= pacing, "gap {gap:?}");
        }
    }

    #[tokio::test]
    async fn endless_paging_is_capped() {
        let (app, token, user) = setup(sample_stub()).await;
        *app.stub().endless_sleep_pages.lock().unwrap() = true;
        let before = app.stub().calls("sleep");
        app.engine().sync_now(user).await;
        assert_eq!(app.stub().calls("sleep") - before, MAX_PAGES);
        assert_eq!(conn(&app, &token).await["last_sync_error"], "unknown");
    }

    #[test]
    fn rollup_ranges_are_chunked() {
        let d = |s: &str| s.parse::<NaiveDate>().unwrap();
        let chunks = date_chunks(d("2026-09-15"), d("2026-12-15"), ROLLUP_CHUNK_DAYS);
        assert_eq!(
            chunks,
            vec![
                (d("2026-09-15"), d("2026-12-14")),
                (d("2026-12-14"), d("2026-12-15"))
            ]
        );
        assert!(date_chunks(d("2026-12-15"), d("2026-12-15"), 90).is_empty());
    }
}
