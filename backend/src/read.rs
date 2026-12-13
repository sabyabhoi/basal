//! Read models for the app's screens. Everything is derived on read from synced rows; scores
//! and baselines are never stored (`docs/scores.md`).

use std::collections::{BTreeMap, HashMap};

use axum::{
    Json,
    extract::{Path, Query, State},
};
use chrono::{Days, NaiveDate};
use rusqlite::{Connection, params};
use serde::Serialize;
use serde_json::{Value, json};

use crate::{
    auth::AuthUser,
    civil, db,
    error::AppError,
    scores::{self, Observed, Score, SleepInput, Typical, VitalInput},
    settings,
    state::AppState,
};

const VITALS: [(&str, &str); 5] = [
    ("resting_hr", "bpm"),
    ("hrv", "ms"),
    ("spo2", "%"),
    ("breathing_rate", "br/min"),
    ("skin_temp", "°C"),
];

const SERIES_METRICS: [(&str, &str); 10] = [
    ("steps", "steps"),
    ("distance", "m"),
    ("resting_hr", "bpm"),
    ("hrv", "ms"),
    ("spo2", "%"),
    ("breathing_rate", "br/min"),
    ("skin_temp", "°C"),
    ("sleep_duration", "min"),
    ("sleep_score", "score"),
    ("recovery_score", "score"),
];

const MAX_SERIES_DAYS: i64 = 366;
const STAGE_ORDER: [&str; 4] = ["awake", "rem", "light", "deep"];
const CLASSIC_ORDER: [&str; 3] = ["awake", "restless", "asleep"];

/// How far back a single-day read loads: observed ranges need 89 days, and the recovery
/// average needs 30 days of recovery scores that each need their own 30-day baseline.
const LOOKBACK_DAYS: u64 = 90;
const SERIES_LOOKBACK_DAYS: u64 = 61;

fn days_before(d: NaiveDate, n: u64) -> NaiveDate {
    d - Days::new(n)
}

fn date_param(q: &HashMap<String, String>, key: &str) -> Result<NaiveDate, AppError> {
    q.get(key)
        .and_then(|s| civil::parse_date(s))
        .ok_or_else(|| AppError::BadRequest(format!("{key} must be a date (YYYY-MM-DD)")))
}

struct SessionRow {
    id: String,
    date: NaiveDate,
    start_utc: i64,
    start_offset_s: i32,
    end_utc: i64,
    end_offset_s: i32,
    stages: bool,
    is_main: bool,
    processed: bool,
    in_bed_min: i64,
    asleep_min: i64,
    awake_min: i64,
    minutes_to_fall_asleep: Option<i64>,
}

struct Segment {
    start_utc: i64,
    end_utc: i64,
    stage: String,
}

struct MainSleep {
    row: SessionRow,
    segments: Vec<Segment>,
}

impl MainSleep {
    fn stage_minutes(&self) -> Vec<(&'static str, i64)> {
        let order: &[&'static str] = if self.row.stages {
            &STAGE_ORDER
        } else {
            &CLASSIC_ORDER
        };
        order
            .iter()
            .map(|stage| {
                let min = self
                    .segments
                    .iter()
                    .filter(|s| s.stage == *stage)
                    .map(|s| (s.end_utc - s.start_utc) / 60)
                    .sum();
                (*stage, min)
            })
            .collect()
    }

    fn score_input(&self) -> SleepInput {
        let restorative = self
            .stage_minutes()
            .iter()
            .filter(|(s, _)| matches!(*s, "deep" | "rem"))
            .map(|(_, m)| m)
            .sum();
        SleepInput {
            // Stages still processing (or never computed) score like a classic sleep.
            stages: self.row.stages && self.row.processed && !self.segments.is_empty(),
            asleep: self.row.asleep_min,
            in_bed: self.row.in_bed_min,
            restorative,
        }
    }

    fn summary(&self) -> serde_json::Map<String, Value> {
        let r = &self.row;
        let efficiency = if r.in_bed_min > 0 {
            (r.asleep_min as f64 / r.in_bed_min as f64 * 1000.0).round() / 1000.0
        } else {
            0.0
        };
        let stages: Vec<Value> = self
            .stage_minutes()
            .into_iter()
            .map(|(stage, minutes)| json!({ "stage": stage, "minutes": minutes }))
            .collect();
        let v = json!({
            "date": r.date.to_string(),
            "start": civil::rfc3339(r.start_utc, r.start_offset_s),
            "end": civil::rfc3339(r.end_utc, r.end_offset_s),
            "kind": if r.stages { "stages" } else { "classic" },
            "in_bed_min": r.in_bed_min,
            "asleep_min": r.asleep_min,
            "awake_min": r.awake_min,
            "efficiency": efficiency,
            "stages": stages,
        });
        match v {
            Value::Object(m) => m,
            _ => unreachable!(),
        }
    }

    fn session(&self) -> Value {
        let mut m = self.summary();
        let r = &self.row;
        m.insert(
            "minutes_to_fall_asleep".into(),
            json!(r.minutes_to_fall_asleep),
        );
        m.insert("processed".into(), json!(r.processed));
        let segments: Vec<Value> = self
            .segments
            .iter()
            .map(|s| {
                json!({
                    "stage": s.stage,
                    "start": civil::rfc3339(s.start_utc, r.start_offset_s),
                    "end": civil::rfc3339(s.end_utc, r.start_offset_s),
                })
            })
            .collect();
        m.insert("segments".into(), Value::Array(segments));
        Value::Object(m)
    }
}

/// A user's synced rows over `[from, to]`, with the derivations the screens need.
struct Data {
    daily: HashMap<String, BTreeMap<NaiveDate, f64>>,
    sleeps: BTreeMap<NaiveDate, MainSleep>,
}

fn parse_date_col(s: String) -> rusqlite::Result<NaiveDate> {
    s.parse().map_err(|e| {
        rusqlite::Error::FromSqlConversionFailure(0, rusqlite::types::Type::Text, Box::new(e))
    })
}

impl Data {
    fn load(c: &Connection, user: i64, from: NaiveDate, to: NaiveDate) -> rusqlite::Result<Self> {
        let (f, t) = (from.to_string(), to.to_string());
        let mut daily: HashMap<String, BTreeMap<NaiveDate, f64>> = HashMap::new();
        let mut stmt = c.prepare(
            "SELECT metric, date, value FROM daily_metrics
             WHERE user_id = ?1 AND date BETWEEN ?2 AND ?3",
        )?;
        let rows = stmt.query_map(params![user, f, t], |r| {
            Ok((
                r.get::<_, String>(0)?,
                parse_date_col(r.get(1)?)?,
                r.get::<_, f64>(2)?,
            ))
        })?;
        for row in rows {
            let (metric, date, value) = row?;
            daily.entry(metric).or_default().insert(date, value);
        }

        let mut stmt = c.prepare(
            "SELECT id, date, start_utc, start_offset_s, end_utc, end_offset_s, kind, is_main,
                    processed, in_bed_min, asleep_min, awake_min, minutes_to_fall_asleep
             FROM sleep_sessions WHERE user_id = ?1 AND date BETWEEN ?2 AND ?3
             ORDER BY date, start_utc",
        )?;
        let sessions = stmt
            .query_map(params![user, f, t], |r| {
                Ok(SessionRow {
                    id: r.get(0)?,
                    date: parse_date_col(r.get(1)?)?,
                    start_utc: r.get(2)?,
                    start_offset_s: r.get(3)?,
                    end_utc: r.get(4)?,
                    end_offset_s: r.get(5)?,
                    stages: r.get::<_, String>(6)? == "stages",
                    is_main: r.get(7)?,
                    processed: r.get(8)?,
                    in_bed_min: r.get(9)?,
                    asleep_min: r.get(10)?,
                    awake_min: r.get(11)?,
                    minutes_to_fall_asleep: r.get(12)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut by_date: BTreeMap<NaiveDate, Vec<SessionRow>> = BTreeMap::new();
        for s in sessions {
            by_date.entry(s.date).or_default().push(s);
        }
        let mut seg_stmt = c.prepare(
            "SELECT start_utc, end_utc, stage FROM sleep_segments
             WHERE user_id = ?1 AND session_id = ?2 ORDER BY start_utc",
        )?;
        let mut sleeps = BTreeMap::new();
        for (date, mut list) in by_date {
            let cands: Vec<(bool, i64)> = list.iter().map(|s| (s.is_main, s.in_bed_min)).collect();
            let Some(i) = scores::pick_main(&cands) else {
                continue;
            };
            let row = list.swap_remove(i);
            let segments = seg_stmt
                .query_map(params![user, row.id], |r| {
                    Ok(Segment {
                        start_utc: r.get(0)?,
                        end_utc: r.get(1)?,
                        stage: r.get(2)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            sleeps.insert(date, MainSleep { row, segments });
        }
        Ok(Self { daily, sleeps })
    }

    fn sleep_score(&self, d: NaiveDate) -> Score {
        scores::sleep_score(self.sleeps.get(&d).map(MainSleep::score_input).as_ref())
    }

    fn recovery(&self, d: NaiveDate) -> Score {
        let vital = |m: &str| {
            let prior = self.prior(m, d);
            VitalInput {
                value: self.value(m, d),
                typical: scores::typical(&prior, scores::floor(m)),
                prior_days: prior.len(),
            }
        };
        scores::recovery_score(
            &vital("hrv"),
            &vital("resting_hr"),
            self.sleep_score(d).value,
        )
    }

    fn value(&self, metric: &str, d: NaiveDate) -> Option<f64> {
        match metric {
            "sleep_duration" => self.sleeps.get(&d).map(|s| s.row.asleep_min as f64),
            "sleep_score" => self.sleep_score(d).value.map(|v| v as f64),
            "recovery_score" => self.recovery(d).value.map(|v| v as f64),
            m => self.daily.get(m).and_then(|v| v.get(&d)).copied(),
        }
    }

    /// Values on `d-30 … d-1`, missing days skipped.
    fn prior(&self, metric: &str, d: NaiveDate) -> Vec<f64> {
        (1..=scores::BASELINE_WINDOW_DAYS)
            .filter_map(|k| self.value(metric, days_before(d, k)))
            .collect()
    }

    fn typical(&self, metric: &str, d: NaiveDate) -> Option<Typical> {
        scores::typical(&self.prior(metric, d), scores::floor(metric))
    }

    fn observed(&self, metric: &str, d: NaiveDate) -> Option<Observed> {
        scores::observed(
            (0..scores::OBSERVED_WINDOW_DAYS).filter_map(|k| self.value(metric, days_before(d, k))),
        )
    }

    fn with_average(&self, mut score: Score, metric: &str, d: NaiveDate) -> Score {
        let prior: Vec<i64> = self.prior(metric, d).iter().map(|v| *v as i64).collect();
        score.average = scores::score_average(&prior);
        score
    }

    /// Value, typical range, verdict, observed range and baseline-window size for one day.
    fn reading(&self, metric: &str, d: NaiveDate) -> serde_json::Map<String, Value> {
        let value = self.value(metric, d);
        let prior = self.prior(metric, d);
        let typical = scores::typical(&prior, scores::floor(metric));
        let mut m = serde_json::Map::new();
        m.insert(
            "verdict".into(),
            json!(scores::verdict(value, typical.as_ref())),
        );
        m.insert("typical".into(), json!(typical));
        m.insert("observed".into(), json!(self.observed(metric, d)));
        m.insert("baseline_days".into(), json!(prior.len()));
        m.insert("value".into(), json!(value));
        m
    }

    fn vital(&self, metric: &'static str, unit: &'static str, d: NaiveDate) -> Value {
        let mut m = self.reading(metric, d);
        m.insert("metric".into(), json!(metric));
        m.insert("unit".into(), json!(unit));
        Value::Object(m)
    }

    fn steps_summary(&self, d: NaiveDate, goal: i64) -> serde_json::Map<String, Value> {
        let round = |m: &str| self.value(m, d).map(|v| v.round() as i64);
        let mut m = self.reading("steps", d);
        m.remove("value");
        m.insert("count".into(), json!(round("steps")));
        m.insert("goal".into(), json!(goal));
        m.insert("distance_m".into(), json!(round("distance")));
        m
    }
}

async fn load(
    state: &AppState,
    user: i64,
    from: NaiveDate,
    to: NaiveDate,
) -> Result<Data, AppError> {
    Ok(db::with_conn(&state.db, move |c| Data::load(c, user, from, to)).await?)
}

async fn last_sync_at(state: &AppState, user: i64) -> Result<Option<String>, AppError> {
    let at: Option<i64> = db::with_conn(&state.db, move |c| {
        use rusqlite::OptionalExtension;
        c.query_row(
            "SELECT last_sync_at FROM google_connections WHERE user_id = ?1",
            [user],
            |r| r.get(0),
        )
        .optional()
        .map(Option::flatten)
    })
    .await?;
    Ok(at.map(civil::rfc3339_utc))
}

pub async fn today(
    user: AuthUser,
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Json<Value>, AppError> {
    let d = date_param(&q, "date")?;
    let data = load(&state, user.id, days_before(d, LOOKBACK_DAYS), d).await?;
    let goal = settings::step_goal(&state, user.id).await?;
    let vitals: Vec<Value> = VITALS.iter().map(|(m, u)| data.vital(m, u, d)).collect();
    Ok(Json(json!({
        "date": d.to_string(),
        "sleep_score": data.with_average(data.sleep_score(d), "sleep_score", d),
        "recovery_score": data.with_average(data.recovery(d), "recovery_score", d),
        "last_sleep": data.sleeps.get(&d).map(MainSleep::summary),
        "steps": data.steps_summary(d, goal),
        "vitals": vitals,
        "last_sync_at": last_sync_at(&state, user.id).await?,
    })))
}

pub async fn sleep(
    user: AuthUser,
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Json<Value>, AppError> {
    let d = date_param(&q, "date")?;
    let data = load(&state, user.id, days_before(d, LOOKBACK_DAYS), d).await?;
    // Typical minutes per stage over the prior 30 nights, for stages those nights had.
    let mut per_stage: BTreeMap<&'static str, Vec<f64>> = BTreeMap::new();
    for k in 1..=scores::BASELINE_WINDOW_DAYS {
        if let Some(s) = data.sleeps.get(&days_before(d, k)) {
            for (stage, min) in s.stage_minutes() {
                per_stage.entry(stage).or_default().push(min as f64);
            }
        }
    }
    let typical_stages: serde_json::Map<String, Value> = per_stage
        .into_iter()
        .filter_map(|(stage, v)| {
            scores::typical(&v, scores::floor("sleep_duration"))
                .map(|t| (stage.to_string(), json!(t)))
        })
        .collect();
    Ok(Json(json!({
        "date": d.to_string(),
        "session": data.sleeps.get(&d).map(MainSleep::session),
        "score": data.with_average(data.sleep_score(d), "sleep_score", d),
        "typical_asleep": data.typical("sleep_duration", d),
        "typical_stages": typical_stages,
    })))
}

pub async fn steps(
    user: AuthUser,
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Json<Value>, AppError> {
    let d = date_param(&q, "date")?;
    let data = load(&state, user.id, days_before(d, LOOKBACK_DAYS), d).await?;
    let goal = settings::step_goal(&state, user.id).await?;
    let day = d.to_string();
    let hours: Vec<(u32, i64)> = db::with_conn(&state.db, move |c| {
        let mut stmt =
            c.prepare("SELECT hour, steps FROM hourly_steps WHERE user_id = ?1 AND date = ?2")?;
        stmt.query_map(params![user.id, day], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()
    })
    .await?;
    let mut hourly: Vec<Option<i64>> = vec![None; 24];
    for (h, s) in hours {
        if let Some(slot) = hourly.get_mut(h as usize) {
            *slot = Some(s);
        }
    }
    let mut m = data.steps_summary(d, goal);
    m.insert("date".into(), json!(d.to_string()));
    m.insert("hourly".into(), json!(hourly));
    Ok(Json(Value::Object(m)))
}

#[derive(Serialize)]
struct Bucket {
    start: String,
    avg: f64,
    min: i64,
    max: i64,
}

pub async fn heart_rate(
    user: AuthUser,
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Json<Value>, AppError> {
    let d = date_param(&q, "date")?;
    let data = load(&state, user.id, d, d).await?;
    let day = d.to_string();
    let buckets: Vec<Bucket> = db::with_conn(&state.db, move |c| {
        let mut stmt = c.prepare(
            "SELECT start_utc, utc_offset_s, avg, min, max FROM heart_rate_5min
             WHERE user_id = ?1 AND date = ?2 ORDER BY start_utc",
        )?;
        stmt.query_map(params![user.id, day], |r| {
            Ok(Bucket {
                start: civil::rfc3339(r.get(0)?, r.get(1)?),
                avg: r.get(2)?,
                min: r.get(3)?,
                max: r.get(4)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()
    })
    .await?;
    Ok(Json(json!({
        "date": d.to_string(),
        "resting_hr": data.value("resting_hr", d),
        "buckets": buckets,
    })))
}

pub async fn series(
    user: AuthUser,
    State(state): State<AppState>,
    Path(metric): Path<String>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Json<Value>, AppError> {
    let (metric, unit) = SERIES_METRICS
        .iter()
        .find(|(m, _)| *m == metric)
        .copied()
        .ok_or(AppError::NotFound)?;
    let from = date_param(&q, "from")?;
    let to = date_param(&q, "to")?;
    let days = (to - from).num_days() + 1;
    if days < 1 {
        return Err(AppError::BadRequest("from must not be after to".into()));
    }
    if days > MAX_SERIES_DAYS {
        return Err(AppError::BadRequest(format!(
            "at most {MAX_SERIES_DAYS} days per request"
        )));
    }
    let data = load(&state, user.id, days_before(from, SERIES_LOOKBACK_DAYS), to).await?;
    let mut sum = 0.0;
    let mut count = 0usize;
    let points: Vec<Value> = from
        .iter_days()
        .take(days as usize)
        .map(|d| {
            let value = data.value(metric, d);
            if let Some(v) = value {
                sum += v;
                count += 1;
            }
            let t = data.typical(metric, d);
            json!({
                "date": d.to_string(),
                "value": value,
                "typical_low": t.as_ref().map(|t| t.low),
                "typical_high": t.as_ref().map(|t| t.high),
            })
        })
        .collect();
    Ok(Json(json!({
        "metric": metric,
        "unit": unit,
        "from": from.to_string(),
        "to": to.to_string(),
        "average": (count > 0).then(|| sum / count as f64),
        "points": points,
    })))
}

#[cfg(test)]
mod tests {
    use axum::http::StatusCode;
    use serde_json::json;

    use super::*;
    use crate::{
        session::unix_now,
        sync::stub::{self, StubHealthApi},
        test_util::{TestApp, test_app_google},
    };

    const PW: &str = "correct horse battery";

    /// User A connected with 40 days of sample data, user B with none.
    async fn setup() -> (TestApp, String, String, NaiveDate) {
        let stub = StubHealthApi::default();
        let today = civil::utc_today(unix_now());
        *stub.data.lock().unwrap() = stub::sample(today, 40);
        let app = test_app_google(stub).await;
        let a = app.token("a@example.com", PW).await;
        let b = app.token("b@example.com", PW).await;
        app.connect(&a).await;
        (app, a, b, today)
    }

    fn null_score(reason: &str, headline: &str) -> Value {
        json!({
            "value": null, "label": null, "headline": headline,
            "unavailable_reason": reason, "average": null, "components": []
        })
    }

    #[tokio::test]
    async fn empty_today_is_all_nulls() {
        let (app, _a, b, _) = setup().await;
        let res = app.get_auth("/api/today?date=2026-12-14", &b).await;
        assert_eq!(res.status, StatusCode::OK);
        let vitals: Vec<Value> = VITALS
            .iter()
            .map(|(m, u)| {
                json!({ "metric": m, "value": null, "unit": u, "typical": null,
                        "observed": null, "verdict": "no_data", "baseline_days": 0 })
            })
            .collect();
        assert_eq!(
            res.json(),
            json!({
                "date": "2026-12-14",
                "sleep_score": null_score("no_sleep", "No sleep recorded for this night."),
                "recovery_score": null_score("no_hrv", "No HRV reading for this morning yet."),
                "last_sleep": null,
                "steps": { "count": null, "goal": 8000, "distance_m": null, "typical": null,
                           "observed": null, "verdict": "no_data", "baseline_days": 0 },
                "vitals": vitals,
                "last_sync_at": null,
            })
        );
    }

    #[tokio::test]
    async fn empty_detail_endpoints() {
        let (app, _a, b, _) = setup().await;
        let sleep = app.get_auth("/api/sleep?date=2026-12-14", &b).await.json();
        assert_eq!(
            sleep,
            json!({
                "date": "2026-12-14", "session": null,
                "score": null_score("no_sleep", "No sleep recorded for this night."),
                "typical_asleep": null, "typical_stages": {}
            })
        );
        let steps = app.get_auth("/api/steps?date=2026-12-14", &b).await.json();
        assert_eq!(
            steps,
            json!({ "date": "2026-12-14", "count": null, "goal": 8000, "distance_m": null,
                    "typical": null, "observed": null, "verdict": "no_data",
                    "baseline_days": 0, "hourly": vec![Value::Null; 24] })
        );
        let hr = app
            .get_auth("/api/heart-rate?date=2026-12-14", &b)
            .await
            .json();
        assert_eq!(
            hr,
            json!({ "date": "2026-12-14", "resting_hr": null, "buckets": [] })
        );
        let s = app
            .get_auth("/api/series/hrv?from=2026-12-13&to=2026-12-14", &b)
            .await
            .json();
        assert_eq!(
            s,
            json!({
                "metric": "hrv", "unit": "ms", "from": "2026-12-13", "to": "2026-12-14",
                "average": null,
                "points": [
                    { "date": "2026-12-13", "value": null, "typical_low": null, "typical_high": null },
                    { "date": "2026-12-14", "value": null, "typical_low": null, "typical_high": null },
                ]
            })
        );
    }

    #[tokio::test]
    async fn today_with_data() {
        let (app, a, _b, today) = setup().await;
        let t = app
            .get_auth(&format!("/api/today?date={today}"), &a)
            .await
            .json();
        assert_eq!(t["date"], today.to_string());
        assert!(t["last_sync_at"].is_string());

        // Sleep: 432 of 450 asleep, 192 deep + REM: 0.5*0.9 + 0.2*1 + 0.3*1 = 0.95.
        let s = &t["sleep_score"];
        assert_eq!(s["value"], 95);
        assert_eq!(s["label"], "Good");
        assert_eq!(s["headline"], "7h 12m asleep, 3h 12m of it deep or REM.");
        assert_eq!(s["average"], 95, "every prior night scored the same");
        assert_eq!(s["unavailable_reason"], json!(null));

        // HRV 72 vs 60 (sd floor 2): z 6 -> 1; RHR 58 vs 60 (floor 1): z 2 -> 1; sleep 0.95.
        let r = &t["recovery_score"];
        assert_eq!(r["value"], 99, "0.5 + 0.25 + 0.2375");
        assert_eq!(r["label"], "Recovered");
        assert_eq!(
            r["headline"],
            "HRV is 20% above your usual and resting heart rate is 2 bpm below your usual."
        );
        assert_eq!(
            r["components"][0]["detail"],
            "72 ms against your usual 60 ms"
        );
        assert!(r["average"].is_i64());

        let last = &t["last_sleep"];
        assert_eq!(last["date"], today.to_string());
        assert_eq!(last["kind"], "stages", "the main sleep, not the nap");
        assert_eq!(last["asleep_min"], 432);
        assert_eq!(last["in_bed_min"], 450);
        assert_eq!(last["efficiency"], 0.96);
        assert!(last["end"].as_str().unwrap().ends_with("T07:00:00+05:30"));
        assert_eq!(
            last["stages"],
            json!([
                { "stage": "awake", "minutes": 18 }, { "stage": "rem", "minutes": 95 },
                { "stage": "light", "minutes": 240 }, { "stage": "deep", "minutes": 97 },
            ])
        );

        assert_eq!(t["steps"]["count"], 8412);
        assert_eq!(t["steps"]["distance_m"], 6200);
        assert_eq!(t["steps"]["typical"]["average"], 8000.0);
        assert_eq!(t["steps"]["baseline_days"], 30);
        assert_eq!(t["steps"]["verdict"], "within", "8412 vs 8000 ± 816");
        assert_eq!(
            t["steps"]["observed"],
            json!({ "min": 7000.0, "max": 9000.0 })
        );

        let v = t["vitals"].as_array().unwrap();
        assert_eq!(v.len(), 5);
        let get = |m: &str| v.iter().find(|x| x["metric"] == m).unwrap().clone();
        assert_eq!(get("hrv")["value"], 72.0);
        assert_eq!(get("hrv")["verdict"], "above");
        assert_eq!(get("hrv")["typical"]["average"], 60.0);
        assert_eq!(get("hrv")["typical"]["low"], 58.0);
        assert_eq!(get("hrv")["typical"]["days"], 30);
        assert_eq!(get("hrv")["baseline_days"], 30);
        assert_eq!(get("hrv")["observed"], json!({ "min": 58.0, "max": 72.0 }));
        assert_eq!(get("resting_hr")["verdict"], "below");
        assert_eq!(get("spo2")["verdict"], "within");
        assert!((get("skin_temp")["value"].as_f64().unwrap() - 0.2).abs() < 1e-9);
        assert_eq!(get("breathing_rate")["unit"], "br/min");
    }

    #[tokio::test]
    async fn stage_sleep_still_processing_scores_like_classic() {
        let stub = StubHealthApi::default();
        let today = civil::utc_today(unix_now());
        let mut data = stub::sample(today, 10);
        for s in data
            .sleep
            .iter_mut()
            .filter(|s| s.date == today && s.is_main)
        {
            s.processed = false;
            s.segments.clear();
        }
        *stub.data.lock().unwrap() = data;
        let app = test_app_google(stub).await;
        let a = app.token("a@example.com", PW).await;
        app.connect(&a).await;
        let s = app
            .get_auth(&format!("/api/sleep?date={today}"), &a)
            .await
            .json();
        // 0.7 * 0.9 + 0.3 * 1.0, not 0.5 * 0.9 + 0.2 * 1.0 + 0.3 * 0 (= 65).
        assert_eq!(s["score"]["value"], 93);
        assert_eq!(
            s["score"]["headline"],
            "7h 12m asleep, 96% of your time in bed."
        );
        assert_eq!(s["score"]["components"].as_array().unwrap().len(), 2);
        assert_eq!(s["session"]["processed"], false);
        assert_eq!(s["session"]["kind"], "stages");
    }

    #[tokio::test]
    async fn building_baseline_counts_days() {
        let stub = StubHealthApi::default();
        let today = civil::utc_today(unix_now());
        *stub.data.lock().unwrap() = stub::sample(today, 4);
        let app = test_app_google(stub).await;
        let a = app.token("a@example.com", PW).await;
        app.connect(&a).await;
        let t = app
            .get_auth(&format!("/api/today?date={today}"), &a)
            .await
            .json();
        assert_eq!(
            t["recovery_score"]["unavailable_reason"],
            "building_baseline"
        );
        assert_eq!(
            t["recovery_score"]["headline"],
            "Basal needs 7 days of HRV and resting heart rate to score recovery. 3 of 7 so far."
        );
        assert_eq!(t["vitals"][1]["verdict"], "no_baseline");
        assert_eq!(t["vitals"][1]["baseline_days"], 3);
        assert_eq!(t["vitals"][1]["typical"], json!(null));
        assert_eq!(t["steps"]["baseline_days"], 3);
        assert_eq!(t["steps"]["verdict"], "no_baseline");
        assert_eq!(
            t["steps"]["observed"],
            json!({ "min": 7000.0, "max": 9000.0 })
        );
        let st = app
            .get_auth(&format!("/api/steps?date={today}"), &a)
            .await
            .json();
        assert_eq!(st["baseline_days"], 3);
        assert_eq!(t["sleep_score"]["average"], json!(null));
    }

    #[tokio::test]
    async fn sleep_steps_heart_rate_with_data() {
        let (app, a, _b, today) = setup().await;
        let s = app
            .get_auth(&format!("/api/sleep?date={today}"), &a)
            .await
            .json();
        let session = &s["session"];
        assert_eq!(session["processed"], true);
        assert_eq!(session["minutes_to_fall_asleep"], 6);
        let segs = session["segments"].as_array().unwrap();
        assert_eq!(segs.len(), 4);
        assert_eq!(segs[0]["stage"], "light");
        assert!(
            segs[0]["start"]
                .as_str()
                .unwrap()
                .ends_with("T23:30:00+05:30")
        );
        assert_eq!(segs[0]["end"], segs[1]["start"], "contiguous");
        assert_eq!(s["score"]["value"], 95);
        assert_eq!(s["typical_asleep"]["average"], 432.0);
        assert_eq!(s["typical_stages"]["deep"]["average"], 97.0);
        assert_eq!(s["typical_stages"]["deep"]["low"], 82.0, "15-minute floor");
        assert_eq!(
            s["typical_stages"]
                .as_object()
                .unwrap()
                .keys()
                .collect::<Vec<_>>(),
            ["awake", "deep", "light", "rem"]
        );

        let st = app
            .get_auth(&format!("/api/steps?date={today}"), &a)
            .await
            .json();
        assert_eq!(st["count"], 8412);
        let hourly = st["hourly"].as_array().unwrap();
        assert_eq!(hourly.len(), 24);
        assert_eq!(hourly[6], json!(null));
        assert_eq!(hourly[7], 612);
        assert_eq!(hourly[20], 600);
        assert_eq!(hourly.iter().filter_map(Value::as_i64).sum::<i64>(), 8412);

        let hr = app
            .get_auth(&format!("/api/heart-rate?date={today}"), &a)
            .await
            .json();
        assert_eq!(hr["resting_hr"], 58.0);
        let b = hr["buckets"].as_array().unwrap();
        assert_eq!(b.len(), 6);
        assert_eq!(
            b[0],
            json!({ "start": format!("{today}T00:00:00+05:30"), "avg": 60.0, "min": 55, "max": 70 })
        );
    }

    #[tokio::test]
    async fn series_with_data_and_validation() {
        let (app, a, _b, today) = setup().await;
        let from = today - Days::new(9);
        let s = app
            .get_auth(&format!("/api/series/hrv?from={from}&to={today}"), &a)
            .await
            .json();
        let points = s["points"].as_array().unwrap();
        assert_eq!(points.len(), 10);
        assert_eq!(points[9]["value"], 72.0);
        assert_eq!(points[9]["typical_low"], 58.0);
        assert_eq!(points[9]["typical_high"], 62.0);
        assert!(s["average"].as_f64().unwrap() > 60.0);

        for metric in SERIES_METRICS.map(|(m, _)| m) {
            let res = app
                .get_auth(&format!("/api/series/{metric}?from={from}&to={today}"), &a)
                .await;
            assert_eq!(res.status, StatusCode::OK, "{metric}");
            let v = res.json();
            assert_eq!(v["points"].as_array().unwrap().len(), 10, "{metric}");
            assert!(!v["points"][9]["value"].is_null(), "{metric}");
        }
        let rec = app
            .get_auth(
                &format!("/api/series/recovery_score?from={today}&to={today}"),
                &a,
            )
            .await
            .json();
        assert_eq!(rec["points"][0]["value"], 99.0);
        assert_eq!(rec["unit"], "score");

        let res = app
            .get_auth("/api/series/calories?from=2026-01-01&to=2026-01-02", &a)
            .await;
        assert_eq!(res.status, StatusCode::NOT_FOUND);
        for q in [
            "from=2026-01-01&to=2027-01-02",
            "from=2026-01-02&to=2026-01-01",
            "from=2026-1-01&to=2026-01-02",
            "to=2026-01-02",
        ] {
            let res = app.get_auth(&format!("/api/series/hrv?{q}"), &a).await;
            assert_eq!(res.status, StatusCode::BAD_REQUEST, "{q}");
            assert!(res.json()["error"].is_string());
        }
        let ok = app
            .get_auth("/api/series/steps?from=2026-01-01&to=2027-01-01", &a)
            .await;
        assert_eq!(ok.json()["points"].as_array().unwrap().len(), 366);
    }

    #[tokio::test]
    async fn date_param_is_required_and_strict() {
        let (app, a, _b, _) = setup().await;
        for path in ["/api/today", "/api/sleep", "/api/steps", "/api/heart-rate"] {
            for q in ["", "?date=yesterday", "?date=2026-02-30"] {
                let res = app.get_auth(&format!("{path}{q}"), &a).await;
                assert_eq!(res.status, StatusCode::BAD_REQUEST, "{path}{q}");
            }
            assert_eq!(
                app.get(&format!("{path}?date=2026-12-14")).await.status,
                401
            );
        }
    }

    #[tokio::test]
    async fn users_never_see_each_other() {
        let (app, a, b, today) = setup().await;
        let q = format!("date={today}");
        for path in ["/api/today", "/api/sleep", "/api/steps", "/api/heart-rate"] {
            let a_body = app.get_auth(&format!("{path}?{q}"), &a).await.body;
            let b_body = app.get_auth(&format!("{path}?{q}"), &b).await.body;
            assert_ne!(a_body, b_body, "{path}");
        }
        let t = app.get_auth(&format!("/api/today?{q}"), &b).await.json();
        assert_eq!(t["last_sleep"], json!(null));
        assert_eq!(t["steps"]["count"], json!(null));
        assert!(
            t["vitals"]
                .as_array()
                .unwrap()
                .iter()
                .all(|v| v["value"].is_null())
        );
        let s = app.get_auth(&format!("/api/sleep?{q}"), &b).await.json();
        assert_eq!(s["session"], json!(null));
        let h = app
            .get_auth(&format!("/api/heart-rate?{q}"), &b)
            .await
            .json();
        assert_eq!(h["buckets"], json!([]));
        let st = app.get_auth(&format!("/api/steps?{q}"), &b).await.json();
        assert!(st["hourly"].as_array().unwrap().iter().all(Value::is_null));
        let se = app
            .get_auth(&format!("/api/series/steps?from={today}&to={today}"), &b)
            .await
            .json();
        assert_eq!(se["points"][0]["value"], json!(null));
        assert_eq!(
            app.get_auth("/api/connection", &b).await.json()["status"],
            "disconnected"
        );
    }

    #[tokio::test]
    async fn settings_round_trip() {
        let (app, a, b, today) = setup().await;
        assert_eq!(
            app.get_auth("/api/settings", &a).await.json(),
            json!({ "step_goal": 8000 })
        );
        let res = app
            .bearer(
                "PUT",
                "/api/settings",
                &a,
                Some(json!({ "step_goal": 10000 })),
            )
            .await;
        assert_eq!(res.status, StatusCode::OK);
        assert_eq!(res.json(), json!({ "step_goal": 10000 }));
        assert_eq!(
            app.get_auth("/api/settings", &a).await.json()["step_goal"],
            10000
        );
        assert_eq!(
            app.get_auth("/api/settings", &b).await.json()["step_goal"],
            8000
        );
        let st = app
            .get_auth(&format!("/api/steps?date={today}"), &a)
            .await
            .json();
        assert_eq!(st["goal"], 10000);
        for bad in [
            json!({ "step_goal": 999 }),
            json!({ "step_goal": 50001 }),
            json!({}),
            json!({ "step_goal": "x" }),
        ] {
            let res = app
                .bearer("PUT", "/api/settings", &a, Some(bad.clone()))
                .await;
            assert_eq!(res.status, StatusCode::BAD_REQUEST, "{bad}");
        }
    }
}
