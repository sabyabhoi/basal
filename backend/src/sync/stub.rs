//! Canned `HealthApi` for tests. Data is held per call kind; errors can be queued per kind
//! and are returned (one per call) before any data. Every call is counted and timestamped,
//! and the next call of a kind can be held open with `block` to stage races.

use std::{
    collections::{HashMap, VecDeque},
    sync::{Arc, Mutex, PoisonError},
    time::Instant,
};

use tokio::sync::Notify;

use async_trait::async_trait;
use chrono::NaiveDate;

use super::google::{
    DailyType, DailyValue, GoogleError, HealthApi, HrBucket, Identity, Page, RollupType,
    SleepRecord, StepInterval, TokenGrant,
};

pub const ALL_SCOPES: &str = "https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly https://www.googleapis.com/auth/googlehealth.health_metrics_and_measurements.readonly https://www.googleapis.com/auth/googlehealth.sleep.readonly";

#[derive(Default)]
pub struct StubData {
    pub daily: HashMap<&'static str, Vec<DailyValue>>,
    pub rollup: HashMap<&'static str, Vec<DailyValue>>,
    pub steps: Vec<StepInterval>,
    pub heart_rate: Vec<HrBucket>,
    pub sleep: Vec<SleepRecord>,
}

pub struct StubHealthApi {
    pub data: Mutex<StubData>,
    /// Scope string returned by `exchange_code`.
    pub scope: Mutex<String>,
    /// `sleep` answers every page with another `nextPageToken`.
    pub endless_sleep_pages: Mutex<bool>,
    /// `healthUserId` returned by `identity`.
    pub health_user_id: Mutex<String>,
    errors: Mutex<HashMap<&'static str, VecDeque<GoogleError>>>,
    calls: Mutex<HashMap<&'static str, usize>>,
    times: Mutex<Vec<Instant>>,
    gates: Mutex<HashMap<&'static str, Gate>>,
}

/// Holds one call open: the stub signals `entered` when the call arrives, then waits for
/// `release` before answering.
#[derive(Clone, Default)]
pub struct Gate {
    pub entered: Arc<Notify>,
    pub release: Arc<Notify>,
}

impl Default for StubHealthApi {
    fn default() -> Self {
        Self {
            data: Mutex::default(),
            scope: Mutex::new(ALL_SCOPES.into()),
            endless_sleep_pages: Mutex::new(false),
            health_user_id: Mutex::new("111".into()),
            errors: Mutex::default(),
            calls: Mutex::default(),
            times: Mutex::default(),
            gates: Mutex::default(),
        }
    }
}

impl StubHealthApi {
    /// Queue `err` for the next call of `kind` ("exchange", "refresh", "revoke", "identity",
    /// "daily", "rollup", "steps", "heart_rate", "sleep").
    pub fn fail(&self, kind: &'static str, err: GoogleError) {
        lock(&self.errors).entry(kind).or_default().push_back(err);
    }

    pub fn calls(&self, kind: &str) -> usize {
        lock(&self.calls).get(kind).copied().unwrap_or(0)
    }

    /// Holds the next call of `kind` open until `gate.release` is notified.
    pub fn block(&self, kind: &'static str) -> Gate {
        let gate = Gate::default();
        lock(&self.gates).insert(kind, gate.clone());
        gate
    }

    /// When each call (of any kind) arrived, in order.
    pub fn call_times(&self) -> Vec<Instant> {
        lock(&self.times).clone()
    }

    async fn enter(&self, kind: &'static str) -> Result<(), GoogleError> {
        lock(&self.times).push(Instant::now());
        *lock(&self.calls).entry(kind).or_default() += 1;
        let gate = lock(&self.gates).remove(kind);
        if let Some(g) = gate {
            g.entered.notify_one();
            g.release.notified().await;
        }
        match lock(&self.errors)
            .get_mut(kind)
            .and_then(VecDeque::pop_front)
        {
            Some(e) => Err(e),
            None => Ok(()),
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn one_page<T>(items: Vec<T>) -> Page<T> {
    Page {
        items,
        next_page_token: None,
    }
}

/// Two pages: the first half with token "2", then the rest.
fn paged<T: Clone>(items: Vec<T>, page: Option<&str>) -> Page<T> {
    let mid = items.len() / 2;
    match page {
        None if mid > 0 => Page {
            items: items[..mid].to_vec(),
            next_page_token: Some("2".into()),
        },
        None => one_page(items),
        Some(_) => one_page(items[mid..].to_vec()),
    }
}

fn grant(scope: String) -> TokenGrant {
    TokenGrant {
        access_token: "stub-access".into(),
        expires_in: 3599,
        refresh_token: Some("stub-refresh".into()),
        scope,
        refresh_token_expires_in: Some(604_799),
    }
}

#[async_trait]
impl HealthApi for StubHealthApi {
    async fn exchange_code(&self, _code: &str) -> Result<TokenGrant, GoogleError> {
        self.enter("exchange").await?;
        Ok(grant(lock(&self.scope).clone()))
    }

    async fn refresh(&self, _refresh_token: &str) -> Result<TokenGrant, GoogleError> {
        self.enter("refresh").await?;
        let mut g = grant(lock(&self.scope).clone());
        g.refresh_token = None;
        Ok(g)
    }

    async fn revoke(&self, _token: &str) -> Result<(), GoogleError> {
        self.enter("revoke").await
    }

    async fn identity(&self, _access: &str) -> Result<Identity, GoogleError> {
        self.enter("identity").await?;
        Ok(Identity {
            health_user_id: lock(&self.health_user_id).clone(),
        })
    }

    async fn daily(
        &self,
        _access: &str,
        t: DailyType,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError> {
        self.enter("daily").await?;
        let items = lock(&self.data)
            .daily
            .get(t.metric())
            .map(|v| v.iter().filter(|d| d.date >= from).cloned().collect())
            .unwrap_or_default();
        Ok(paged(items, page))
    }

    async fn daily_rollup(
        &self,
        _access: &str,
        t: RollupType,
        from: NaiveDate,
        to: NaiveDate,
        _page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError> {
        self.enter("rollup").await?;
        let items = lock(&self.data)
            .rollup
            .get(t.metric())
            .map(|v| {
                v.iter()
                    .filter(|d| d.date >= from && d.date < to)
                    .cloned()
                    .collect()
            })
            .unwrap_or_default();
        Ok(one_page(items))
    }

    async fn steps(
        &self,
        _access: &str,
        from: NaiveDate,
        to: NaiveDate,
        _page: Option<&str>,
    ) -> Result<Page<StepInterval>, GoogleError> {
        self.enter("steps").await?;
        let items = lock(&self.data)
            .steps
            .iter()
            .filter(|s| s.date >= from && s.date < to)
            .cloned()
            .collect();
        Ok(one_page(items))
    }

    async fn heart_rate(
        &self,
        _access: &str,
        start: i64,
        end: i64,
        _page: Option<&str>,
    ) -> Result<Page<HrBucket>, GoogleError> {
        self.enter("heart_rate").await?;
        let items = lock(&self.data)
            .heart_rate
            .iter()
            .filter(|b| b.start_utc >= start && b.start_utc < end)
            .cloned()
            .collect();
        Ok(one_page(items))
    }

    async fn sleep(
        &self,
        _access: &str,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<SleepRecord>, GoogleError> {
        self.enter("sleep").await?;
        if *lock(&self.endless_sleep_pages) {
            return Ok(Page {
                items: vec![],
                next_page_token: Some("again".into()),
            });
        }
        let items = lock(&self.data)
            .sleep
            .iter()
            .filter(|s| s.date >= from)
            .cloned()
            .collect();
        Ok(paged(items, page))
    }
}

/// UTC offset of the sample data: +05:30, so tests see local times in RFC 3339 output.
pub const SAMPLE_OFFSET: i32 = 19_800;

/// `days` days of data ending on `today` (civil dates at +05:30). Today's values:
/// resting HR 58, HRV 72, SpO2 96, breathing 14.8, skin temp +0.2, steps 8412 (hours 7-20),
/// distance 6200 m, main sleep 23:30-07:00 (450 min in bed, 432 asleep: light 240, deep 97,
/// rem 95, awake 18) plus a 60-minute nap. Prior days cycle: resting HR 59/60/61, HRV
/// 58/60/62, steps 7000/8000/9000; the same sleep every night; hourly steps for 3 days.
/// Heart rate: six 5-minute buckets from local midnight today (avg 60-65).
pub fn sample(today: NaiveDate, days: u64) -> StubData {
    use super::google::{SleepKind, SleepSegment};
    let mut data = StubData::default();
    for k in 0..days {
        let d = today - chrono::Days::new(k);
        let cycle = (k % 3) as usize;
        let pick = |t: f64, c: [f64; 3]| if k == 0 { t } else { c[cycle] };
        for (metric, value) in [
            ("resting_hr", pick(58.0, [59.0, 60.0, 61.0])),
            ("hrv", pick(72.0, [58.0, 60.0, 62.0])),
            ("spo2", 96.0),
            ("breathing_rate", 14.8),
            ("skin_temp", 0.2),
        ] {
            data.daily
                .entry(metric)
                .or_default()
                .push(DailyValue { date: d, value });
        }
        data.rollup.entry("steps").or_default().push(DailyValue {
            date: d,
            value: pick(8412.0, [7000.0, 8000.0, 9000.0]),
        });
        data.rollup.entry("distance").or_default().push(DailyValue {
            date: d,
            value: 6200.0,
        });

        let midnight =
            d.and_hms_opt(0, 0, 0).unwrap().and_utc().timestamp() - i64::from(SAMPLE_OFFSET);
        if k < 3 {
            for hour in 7..=20u32 {
                let count = if hour == 7 { 612 } else { 600 };
                data.steps.push(StepInterval {
                    end_utc: midnight + i64::from(hour) * 3600 + 60,
                    utc_offset_s: SAMPLE_OFFSET,
                    date: d,
                    hour,
                    count: if k == 0 { count } else { 500 },
                });
            }
        }
        let start = midnight - 1800;
        let at = |min: i64| start + min * 60;
        let segments = [
            (0, 240, "light"),
            (240, 337, "deep"),
            (337, 432, "rem"),
            (432, 450, "awake"),
        ]
        .map(|(a, b, stage)| SleepSegment {
            start_utc: at(a),
            end_utc: at(b),
            stage,
        })
        .to_vec();
        data.sleep.push(SleepRecord {
            id: format!("users/me/dataTypes/sleep/dataPoints/main-{d}"),
            date: d,
            start_utc: start,
            start_offset_s: SAMPLE_OFFSET,
            end_utc: at(450),
            end_offset_s: SAMPLE_OFFSET,
            kind: SleepKind::Stages,
            is_main: true,
            processed: true,
            in_bed_min: 450,
            asleep_min: 432,
            awake_min: 18,
            minutes_to_fall_asleep: Some(6),
            segments,
        });
        if k == 0 {
            // A nap, not flagged main: must not be picked as the main sleep.
            data.sleep.push(SleepRecord {
                id: format!("users/me/dataTypes/sleep/dataPoints/nap-{d}"),
                date: d,
                start_utc: midnight + 14 * 3600,
                start_offset_s: SAMPLE_OFFSET,
                end_utc: midnight + 15 * 3600,
                end_offset_s: SAMPLE_OFFSET,
                kind: SleepKind::Classic,
                is_main: false,
                processed: true,
                in_bed_min: 60,
                asleep_min: 55,
                awake_min: 5,
                minutes_to_fall_asleep: None,
                segments: vec![],
            });
            for i in 0..6 {
                data.heart_rate.push(HrBucket {
                    start_utc: midnight + i * 300,
                    avg: 60.0 + i as f64,
                    min: 55,
                    max: 70,
                });
            }
        }
    }
    data
}
