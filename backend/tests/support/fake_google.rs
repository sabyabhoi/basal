//! A fake Google (OAuth + Health API v4) for end-to-end tests. Used by `tests/e2e_google.rs`
//! and by `cargo run --example fake_google -- --addr 127.0.0.1:3399` (see `e2e/run.sh`).
//! Responses copy the shapes in Google's docs: int64 values as strings, civil date/time
//! objects, UTC offsets as Duration strings. Filter date bounds and page tokens are honoured.
//!
//! # Seed
//!
//! Deterministic, relative to the CURRENT UTC DATE (`T`), with UTC offset `"0s"` everywhere
//! (so civil time = UTC). Data exists for `T-90 … T`.
//!
//! | Data | `T` (today) | Day `T-k`, k >= 1 |
//! |---|---|---|
//! | resting HR (bpm) | 58 | cycles 59, 60, 61 (k % 3 = 0, 1, 2) |
//! | HRV RMSSD (ms) | 72 (so "above" usual) | cycles 58, 60, 62 |
//! | SpO2 (%) | 96 | 96 |
//! | breathing rate | 14.8 | 14.8 |
//! | skin temp | nightly 34.6 = baseline 34.4 + 0.2 | same |
//! | steps | 8412: 612 at 07:00, 600 each hour 08:00-20:00 | cycles 7000, 8000, 9000 spread over 07:00-20:00 |
//! | distance | 6200 m | 6200 m |
//! | main sleep ending that day | 23:30 -> 07:00, 450 min in bed, 432 asleep; STAGES: light 240, deep 97, rem 95, awake 18 | 23:30 -> 06:50, 440 in bed, 420 asleep; light 230, deep 95, rem 95, awake 20 |
//! | heart rate (5 min rollup) | 00:00-00:55, avg 60 + i, min 55, max 70 | 12 buckets from 00:00 |
//!
//! OAuth: `/o/oauth2/v2/auth` redirects straight back with `code=e2e-code` and all three scopes;
//! `/token` accepts any code or refresh token; `/revoke` answers 200. Health endpoints need a
//! bearer token.

#![allow(dead_code)]

use std::{collections::HashMap, net::SocketAddr};

use axum::{
    Json, Router,
    extract::{Path, Query},
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use chrono::{DateTime, Datelike, Days, NaiveDate, Utc};
use serde_json::{Value, json};

pub const SCOPES: &str = "https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly https://www.googleapis.com/auth/googlehealth.health_metrics_and_measurements.readonly https://www.googleapis.com/auth/googlehealth.sleep.readonly";
pub const DAYS_BACK: u64 = 90;

pub fn router() -> Router {
    Router::new()
        .route("/o/oauth2/v2/auth", get(authorize))
        .route("/token", post(token))
        .route("/revoke", post(|| async { StatusCode::OK }))
        .route("/v4/users/me/identity", get(identity))
        .route(
            "/v4/users/me/dataTypes/{data_type}/{method}",
            get(data_get).post(data_post),
        )
}

/// Binds `addr` (port 0 for a random one), serves in the background, returns the bound address.
pub async fn spawn(addr: SocketAddr) -> SocketAddr {
    let listener = tokio::net::TcpListener::bind(addr).await.unwrap();
    let bound = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, router()).await.unwrap() });
    bound
}

fn today() -> NaiveDate {
    Utc::now().date_naive()
}

async fn authorize(Query(q): Query<HashMap<String, String>>) -> Response {
    let (Some(redirect), Some(state)) = (q.get("redirect_uri"), q.get("state")) else {
        return (StatusCode::BAD_REQUEST, "missing redirect_uri or state").into_response();
    };
    let mut url = reqwest::Url::parse(redirect).unwrap();
    url.query_pairs_mut()
        .append_pair("code", "e2e-code")
        .append_pair("state", state)
        .append_pair("scope", SCOPES);
    // Google answers 302 Found.
    (StatusCode::FOUND, [(header::LOCATION, url.to_string())]).into_response()
}

async fn token(body: String) -> Response {
    let form: HashMap<String, String> = url_form(&body);
    match form.get("grant_type").map(String::as_str) {
        Some("authorization_code") | Some("refresh_token") => Json(json!({
            "access_token": "e2e-access-token",
            "expires_in": 3599,
            "refresh_token": "e2e-refresh-token",
            "scope": SCOPES,
            "token_type": "Bearer",
        }))
        .into_response(),
        _ => (
            StatusCode::BAD_REQUEST,
            Json(json!({ "error": "unsupported_grant_type" })),
        )
            .into_response(),
    }
}

fn url_form(body: &str) -> HashMap<String, String> {
    reqwest::Url::parse(&format!("http://x/?{body}"))
        .unwrap()
        .query_pairs()
        .into_owned()
        .collect()
}

fn authorized(headers: &HeaderMap) -> bool {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.starts_with("Bearer ") && v.len() > 7)
}

fn unauthorized() -> Response {
    (
        StatusCode::UNAUTHORIZED,
        Json(json!({ "error": { "code": 401, "status": "UNAUTHENTICATED",
            "message": "Request had invalid authentication credentials." } })),
    )
        .into_response()
}

async fn identity(headers: HeaderMap) -> Response {
    if !authorized(&headers) {
        return unauthorized();
    }
    Json(json!({
        "name": "users/me/identity",
        "legacyUserId": "E2E123",
        "healthUserId": "222222000000000001",
    }))
    .into_response()
}

fn bad_request(msg: &str) -> Response {
    (
        StatusCode::BAD_REQUEST,
        Json(json!({ "error": { "code": 400, "status": "INVALID_ARGUMENT", "message": msg } })),
    )
        .into_response()
}

// ---- seed ----

/// `T-k` for k in 0..=90, oldest first.
fn seed_days() -> Vec<(u64, NaiveDate)> {
    let t = today();
    (0..=DAYS_BACK)
        .rev()
        .map(|k| (k, t - Days::new(k)))
        .collect()
}

fn cycle(k: u64, today: f64, values: [f64; 3]) -> f64 {
    if k == 0 {
        today
    } else {
        values[(k % 3) as usize]
    }
}

fn daily_steps(k: u64) -> i64 {
    cycle(k, 8412.0, [7000.0, 8000.0, 9000.0]) as i64
}

/// Steps per hour 7..=20 summing to the day's total (the remainder goes to 07:00).
fn hourly_steps(k: u64) -> Vec<(u32, i64)> {
    let total = daily_steps(k);
    let per = total / 14;
    (7..=20)
        .map(|h| (h, if h == 7 { total - per * 13 } else { per }))
        .collect()
}

fn civil(d: NaiveDate) -> Value {
    json!({ "year": d.year(), "month": d.month(), "day": d.day() })
}

fn civil_dt(t: DateTime<Utc>) -> Value {
    use chrono::Timelike;
    json!({ "date": civil(t.date_naive()), "time": { "hours": t.hour(), "minutes": t.minute() } })
}

fn rfc(t: DateTime<Utc>) -> String {
    t.format("%Y-%m-%dT%H:%M:%SZ").to_string()
}

fn at(d: NaiveDate, h: u32, m: u32) -> DateTime<Utc> {
    d.and_hms_opt(h, m, 0).unwrap().and_utc()
}

fn daily_point(data_type: &str, k: u64, d: NaiveDate) -> Option<Value> {
    let date = civil(d);
    let (key, inner) = match data_type {
        "daily-resting-heart-rate" => (
            "dailyRestingHeartRate",
            json!({ "date": date, "beatsPerMinute": format!("{}", cycle(k, 58.0, [59.0, 60.0, 61.0]) as i64),
                    "dailyRestingHeartRateMetadata": { "calculationMethod": "WITH_SLEEP" } }),
        ),
        "daily-heart-rate-variability" => (
            "dailyHeartRateVariability",
            json!({ "date": date, "averageHeartRateVariabilityMilliseconds": cycle(k, 72.0, [58.0, 60.0, 62.0]),
                    "deepSleepRootMeanSquareOfSuccessiveDifferencesMilliseconds": 75.0,
                    "nonRemHeartRateBeatsPerMinute": "56", "entropy": 2.0 }),
        ),
        "daily-oxygen-saturation" => (
            "dailyOxygenSaturation",
            json!({ "date": date, "averagePercentage": 96.0, "lowerBoundPercentage": 94.0,
                    "upperBoundPercentage": 98.0, "standardDeviationPercentage": 0.8 }),
        ),
        "daily-respiratory-rate" => (
            "dailyRespiratoryRate",
            json!({ "date": date, "breathsPerMinute": 14.8 }),
        ),
        "daily-sleep-temperature-derivations" => (
            "dailySleepTemperatureDerivations",
            json!({ "date": date, "nightlyTemperatureCelsius": 34.6, "baselineTemperatureCelsius": 34.4,
                    "relativeNightlyStddev30dCelsius": 0.3 }),
        ),
        _ => return None,
    };
    Some(
        json!({ "dataPointName": format!("users/222222000000000001/dataTypes/{data_type}/dataPoints/{d}"), key: inner }),
    )
}

fn sleep_point(k: u64, d: NaiveDate) -> Value {
    let night = d - Days::new(1);
    let start = at(night, 23, 30);
    // (light, deep, rem, awake) minutes, in that order through the night.
    let (light, deep, rem, awake) = if k == 0 {
        (240, 97, 95, 18)
    } else {
        (230, 95, 95, 20)
    };
    let in_bed = light + deep + rem + awake;
    let end = start + chrono::Duration::minutes(in_bed);
    let mut t = start;
    let stages: Vec<Value> = [("LIGHT", light), ("DEEP", deep), ("REM", rem), ("AWAKE", awake)]
        .into_iter()
        .map(|(ty, min)| {
            let s = t;
            t += chrono::Duration::minutes(min);
            json!({ "startTime": rfc(s), "startUtcOffset": "0s", "endTime": rfc(t), "endUtcOffset": "0s",
                    "type": ty, "createTime": rfc(end), "updateTime": rfc(end) })
        })
        .collect();
    json!({
        "dataPointName": format!("users/222222000000000001/dataTypes/sleep/dataPoints/sleep-{d}"),
        "sleep": {
            "interval": {
                "startTime": rfc(start), "startUtcOffset": "0s", "endTime": rfc(end), "endUtcOffset": "0s",
                "civilStartTime": civil_dt(start), "civilEndTime": civil_dt(end),
            },
            "type": "STAGES",
            "stages": stages,
            "metadata": { "stagesStatus": "SUCCEEDED", "processed": true, "nap": false,
                          "manuallyEdited": false, "mainSleep": true },
            "summary": {
                "minutesInSleepPeriod": in_bed.to_string(), "minutesAfterWakeUp": "0",
                "minutesToFallAsleep": "6", "minutesAsleep": (in_bed - awake).to_string(),
                "minutesAwake": awake.to_string(),
                "stagesSummary": [
                    { "type": "LIGHT", "minutes": light.to_string(), "count": "4" },
                    { "type": "DEEP", "minutes": deep.to_string(), "count": "3" },
                    { "type": "REM", "minutes": rem.to_string(), "count": "3" },
                    { "type": "AWAKE", "minutes": awake.to_string(), "count": "1" },
                ],
            },
            "createTime": rfc(end), "updateTime": rfc(end),
        }
    })
}

fn steps_points() -> Vec<(NaiveDate, Value)> {
    let mut out = vec![];
    for (k, d) in seed_days() {
        for (h, count) in hourly_steps(k) {
            let (s, e) = (at(d, h, 0), at(d, h, 59));
            out.push((
                d,
                json!({ "steps": {
                    "interval": { "startTime": rfc(s), "startUtcOffset": "0s", "endTime": rfc(e),
                                  "endUtcOffset": "0s", "civilStartTime": civil_dt(s), "civilEndTime": civil_dt(e) },
                    "count": count.to_string(),
                } }),
            ));
        }
    }
    out
}

// ---- filters and paging ----

/// The `>= "X"` and `< "X"` bounds of an AIP-160 filter on `field`, as civil dates.
fn bounds(filter: &str, field: &str) -> Result<(Option<NaiveDate>, Option<NaiveDate>), String> {
    let mut lo = None;
    let mut hi = None;
    for clause in filter.split(" AND ") {
        let clause = clause.trim();
        let rest = clause
            .strip_prefix(field)
            .ok_or_else(|| format!("unexpected filter field in {clause:?}"))?
            .trim();
        let (op, value) = rest
            .split_once(' ')
            .ok_or_else(|| format!("bad clause {clause:?}"))?;
        let value = value.trim().trim_matches('"');
        let date = NaiveDate::parse_from_str(&value[..10.min(value.len())], "%Y-%m-%d")
            .map_err(|_| format!("bad date {value:?}"))?;
        match op {
            ">=" => lo = Some(date),
            "<" => hi = Some(date),
            _ => return Err(format!("operator {op} not allowed")),
        }
    }
    Ok((lo, hi))
}

fn in_bounds(d: NaiveDate, (lo, hi): (Option<NaiveDate>, Option<NaiveDate>)) -> bool {
    lo.is_none_or(|lo| d >= lo) && hi.is_none_or(|hi| d < hi)
}

/// Offset-based pages: the token is the index of the next item.
fn page(items: Vec<Value>, size: usize, token: Option<&str>, key: &str) -> Value {
    let start: usize = token.and_then(|t| t.parse().ok()).unwrap_or(0);
    let end = (start + size).min(items.len());
    let next = if end < items.len() {
        end.to_string()
    } else {
        String::new()
    };
    let mut body = json!({ key: items.get(start..end).unwrap_or(&[]) });
    body["nextPageToken"] = next.into();
    body
}

async fn data_get(
    headers: HeaderMap,
    Path((data_type, method)): Path<(String, String)>,
    Query(q): Query<HashMap<String, String>>,
) -> Response {
    if !authorized(&headers) {
        return unauthorized();
    }
    if method != "dataPoints:reconcile" {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    let filter = q.get("filter").map(String::as_str).unwrap_or("");
    let token = q.get("pageToken").map(String::as_str);
    let max = if data_type == "sleep" { 25 } else { 10_000 };
    let size = q
        .get("pageSize")
        .and_then(|s| s.parse::<usize>().ok())
        .unwrap_or(if data_type == "sleep" { 25 } else { 1440 })
        .min(max);
    if filter.contains('-') && filter.split('"').step_by(2).any(|p| p.contains('-')) {
        return bad_request("INVALID_DATA_POINT_FILTER: use snake_case data type names");
    }
    let snake = data_type.replace('-', "_");
    let items: Vec<Value> = match data_type.as_str() {
        "steps" => match bounds(filter, "steps.interval.civil_start_time") {
            Ok(b) => steps_points()
                .into_iter()
                .filter(|(d, _)| in_bounds(*d, b))
                .map(|(_, v)| v)
                .collect(),
            Err(e) => return bad_request(&e),
        },
        "sleep" => match bounds(filter, "sleep.interval.civil_end_time") {
            Ok(b) => seed_days()
                .into_iter()
                .filter(|(_, d)| in_bounds(*d, b))
                .map(|(k, d)| sleep_point(k, d))
                .collect(),
            Err(e) => return bad_request(&e),
        },
        _ => match bounds(filter, &format!("{snake}.date")) {
            Ok(b) => {
                let items: Option<Vec<Value>> = seed_days()
                    .into_iter()
                    .filter(|(_, d)| in_bounds(*d, b))
                    .map(|(k, d)| daily_point(&data_type, k, d))
                    .collect();
                match items {
                    Some(i) => i,
                    None => return (StatusCode::NOT_FOUND, "unknown data type").into_response(),
                }
            }
            Err(e) => return bad_request(&e),
        },
    };
    Json(page(items, size, token, "dataPoints")).into_response()
}

fn body_date(v: &Value) -> Option<NaiveDate> {
    let n = |k: &str| v.get(k)?.as_u64();
    NaiveDate::from_ymd_opt(n("year")? as i32, n("month")? as u32, n("day")? as u32)
}

async fn data_post(
    headers: HeaderMap,
    Path((data_type, method)): Path<(String, String)>,
    body: String,
) -> Response {
    if !authorized(&headers) {
        return unauthorized();
    }
    // Google rejects zero-padded numbers ("Octal/hex numbers are not valid JSON").
    let Ok(req) = serde_json::from_str::<Value>(&body) else {
        return bad_request("Invalid JSON payload received.");
    };
    let token = req.get("pageToken").and_then(Value::as_str);
    match (data_type.as_str(), method.as_str()) {
        ("steps" | "distance", "dataPoints:dailyRollUp") => {
            if req["windowSizeDays"] != 1 {
                return bad_request("windowSizeDays must be 1 in this fake");
            }
            let (Some(from), Some(to)) = (
                body_date(&req["range"]["start"]["date"]),
                body_date(&req["range"]["end"]["date"]),
            ) else {
                return bad_request("range.start/end need civil dates");
            };
            let size = req
                .get("pageSize")
                .and_then(Value::as_u64)
                .unwrap_or(90)
                .min(90) as usize;
            let items = seed_days()
                .into_iter()
                .filter(|(_, d)| *d >= from && *d < to)
                .map(|(k, d)| {
                    let value = if data_type == "steps" {
                        json!({ "steps": { "countSum": daily_steps(k).to_string() } })
                    } else {
                        json!({ "distance": { "millimetersSum": "6200000" } })
                    };
                    let mut p = json!({
                        "civilStartTime": { "date": civil(d), "time": {} },
                        "civilEndTime": { "date": civil(d + Days::new(1)), "time": {} },
                    });
                    p.as_object_mut()
                        .unwrap()
                        .extend(value.as_object().unwrap().clone());
                    p
                })
                .collect();
            Json(page(items, size, token, "rollupDataPoints")).into_response()
        }
        ("heart-rate", "dataPoints:rollUp") => {
            if req["windowSize"] != "300s" {
                return bad_request("windowSize must be 300s in this fake");
            }
            let parse = |k: &str| {
                req["range"][k]
                    .as_str()
                    .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                    .map(|d| d.with_timezone(&Utc))
            };
            let (Some(start), Some(end)) = (parse("startTime"), parse("endTime")) else {
                return bad_request("range needs startTime and endTime");
            };
            if end - start > chrono::Duration::days(14) {
                return bad_request("INVALID_TIME_RANGE: heart-rate rollUp is limited to 14 days");
            }
            let size = req.get("pageSize").and_then(Value::as_u64).unwrap_or(1440) as usize;
            let items = seed_days()
                .into_iter()
                .flat_map(|(_, d)| {
                    (0..12).map(move |i| (at(d, 0, 0) + chrono::Duration::minutes(5 * i), i))
                })
                .filter(|(t, _)| *t >= start && *t < end)
                .map(|(t, i)| {
                    json!({
                        "startTime": rfc(t),
                        "endTime": rfc(t + chrono::Duration::minutes(5)),
                        "heartRate": { "beatsPerMinuteMin": "55", "beatsPerMinuteMax": "70",
                                       "beatsPerMinuteAvg": 60.0 + i as f64 },
                    })
                })
                .collect();
            Json(page(items, size, token, "rollupDataPoints")).into_response()
        }
        _ => (StatusCode::NOT_FOUND, "not found").into_response(),
    }
}
