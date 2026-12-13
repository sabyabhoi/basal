//! Google Health API v4 and Google OAuth, behind the `HealthApi` trait.
//!
//! Each trait method is ONE HTTP request (one page). Paging, pacing, retries and the
//! refresh-on-401 live in `sync::Fetcher`, so they are tested against the stub too.
//!
//! Wire facts (see `tests/fixtures/google/`): int64 values arrive as JSON strings; data type
//! ids are kebab-case in paths and snake_case inside filters; civil dates in JSON bodies are
//! `{year, month, day}` numbers (never zero-padded, Google rejects `08` as octal); UTC offsets
//! are Duration strings like `"-14400s"`.

use async_trait::async_trait;
use chrono::{DateTime, NaiveDate, Timelike};
use reqwest::{Client, StatusCode, Url};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::config::GoogleConfig;

/// The three read scopes Basal asks for, keyed as the API reports them in `missing_scopes`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Scope {
    Activity,
    HealthMetrics,
    Sleep,
}

impl Scope {
    pub const ALL: [Scope; 3] = [Scope::Activity, Scope::HealthMetrics, Scope::Sleep];

    pub fn key(self) -> &'static str {
        match self {
            Self::Activity => "activity",
            Self::HealthMetrics => "health_metrics",
            Self::Sleep => "sleep",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|s| s.key() == key)
    }

    pub fn url(self) -> &'static str {
        match self {
            Self::Activity => {
                "https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly"
            }
            Self::HealthMetrics => {
                "https://www.googleapis.com/auth/googlehealth.health_metrics_and_measurements.readonly"
            }
            Self::Sleep => "https://www.googleapis.com/auth/googlehealth.sleep.readonly",
        }
    }

    /// The scopes present in a space-separated OAuth `scope` string.
    pub fn parse_granted(scope: &str) -> Vec<Scope> {
        let granted: Vec<&str> = scope.split_whitespace().collect();
        Self::ALL
            .into_iter()
            .filter(|s| granted.contains(&s.url()))
            .collect()
    }
}

/// The five daily vitals, read with `dataPoints:reconcile` and a `{t}.date` filter.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DailyType {
    RestingHr,
    Hrv,
    Spo2,
    BreathingRate,
    SkinTemp,
}

impl DailyType {
    pub const ALL: [DailyType; 5] = [
        Self::RestingHr,
        Self::Hrv,
        Self::Spo2,
        Self::BreathingRate,
        Self::SkinTemp,
    ];

    /// kebab-case id used in URL paths.
    pub fn path(self) -> &'static str {
        match self {
            Self::RestingHr => "daily-resting-heart-rate",
            Self::Hrv => "daily-heart-rate-variability",
            Self::Spo2 => "daily-oxygen-saturation",
            Self::BreathingRate => "daily-respiratory-rate",
            Self::SkinTemp => "daily-sleep-temperature-derivations",
        }
    }

    /// `daily_metrics.metric`.
    pub fn metric(self) -> &'static str {
        match self {
            Self::RestingHr => "resting_hr",
            Self::Hrv => "hrv",
            Self::Spo2 => "spo2",
            Self::BreathingRate => "breathing_rate",
            Self::SkinTemp => "skin_temp",
        }
    }

    /// The camelCase union key of the data point JSON.
    fn json_key(self) -> &'static str {
        match self {
            Self::RestingHr => "dailyRestingHeartRate",
            Self::Hrv => "dailyHeartRateVariability",
            Self::Spo2 => "dailyOxygenSaturation",
            Self::BreathingRate => "dailyRespiratoryRate",
            Self::SkinTemp => "dailySleepTemperatureDerivations",
        }
    }

    /// The value Basal stores, from the data point's union object.
    fn value(self, v: &Value) -> Option<f64> {
        let num = |k: &str| v.get(k).and_then(flex_f64);
        match self {
            Self::RestingHr => num("beatsPerMinute"),
            Self::Hrv => num("averageHeartRateVariabilityMilliseconds"),
            Self::Spo2 => num("averagePercentage"),
            Self::BreathingRate => num("breathsPerMinute"),
            Self::SkinTemp => {
                Some(num("nightlyTemperatureCelsius")? - num("baselineTemperatureCelsius")?)
            }
        }
    }
}

/// Daily totals read with `dataPoints:dailyRollUp`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RollupType {
    Steps,
    Distance,
}

impl RollupType {
    pub fn path(self) -> &'static str {
        match self {
            Self::Steps => "steps",
            Self::Distance => "distance",
        }
    }

    pub fn metric(self) -> &'static str {
        self.path()
    }

    /// Steps as a count; distance converted from millimetres to metres.
    fn value(self, point: &Value) -> Option<f64> {
        match self {
            Self::Steps => point.pointer("/steps/countSum").and_then(flex_f64),
            Self::Distance => point
                .pointer("/distance/millimetersSum")
                .and_then(flex_f64)
                .map(|mm| mm / 1000.0),
        }
    }
}

/// OAuth token endpoint response. Hand-written `Debug` keeps tokens out of logs.
#[derive(Clone, Deserialize)]
pub struct TokenGrant {
    pub access_token: String,
    pub expires_in: i64,
    #[serde(default)]
    pub refresh_token: Option<String>,
    #[serde(default)]
    pub scope: String,
    /// Only sent for clients in Testing status (7-day refresh tokens).
    #[serde(default)]
    pub refresh_token_expires_in: Option<i64>,
}

impl std::fmt::Debug for TokenGrant {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TokenGrant")
            .field("expires_in", &self.expires_in)
            .field("scope", &self.scope)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Identity {
    pub health_user_id: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Page<T> {
    pub items: Vec<T>,
    pub next_page_token: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DailyValue {
    pub date: NaiveDate,
    pub value: f64,
}

/// One reconciled steps interval (usually a minute), placed on its civil hour.
#[derive(Debug, Clone, PartialEq)]
pub struct StepInterval {
    pub end_utc: i64,
    pub utc_offset_s: i32,
    pub date: NaiveDate,
    pub hour: u32,
    pub count: i64,
}

/// One heart-rate rollup window. The rollup carries no UTC offset.
#[derive(Debug, Clone, PartialEq)]
pub struct HrBucket {
    pub start_utc: i64,
    pub avg: f64,
    pub min: i64,
    pub max: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SleepKind {
    Stages,
    Classic,
}

impl SleepKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stages => "stages",
            Self::Classic => "classic",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct SleepSegment {
    pub start_utc: i64,
    pub end_utc: i64,
    pub stage: &'static str,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SleepRecord {
    /// Google's `dataPointName`; the upsert key.
    pub id: String,
    /// Civil date the sleep ended on.
    pub date: NaiveDate,
    pub start_utc: i64,
    pub start_offset_s: i32,
    pub end_utc: i64,
    pub end_offset_s: i32,
    pub kind: SleepKind,
    pub is_main: bool,
    pub processed: bool,
    pub in_bed_min: i64,
    pub asleep_min: i64,
    pub awake_min: i64,
    pub minutes_to_fall_asleep: Option<i64>,
    pub segments: Vec<SleepSegment>,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum GoogleError {
    /// 401 from the Health API: the access token is expired or revoked.
    #[error("google rejected the access token")]
    Unauthorized,
    /// The refresh token (or code) is dead: expired, revoked, or the 7-day Testing expiry.
    #[error("invalid_grant")]
    InvalidGrant,
    #[error("google account has no google health profile")]
    AccountNotLinked,
    #[error("missing oauth scope {}", .0.key())]
    MissingScope(Scope),
    #[error("google rate limited the request")]
    RateLimited,
    #[error("google is unavailable")]
    Unavailable,
    #[error("network error: {0}")]
    Network(String),
    /// Anything else. Carries the status and Google's reason, never a token or body.
    #[error("google error: {0}")]
    Other(String),
}

/// The Google side of Basal. Object safe; real impl `GoogleClient`, test impl `stub::StubHealthApi`.
#[async_trait]
pub trait HealthApi: Send + Sync {
    async fn exchange_code(&self, code: &str) -> Result<TokenGrant, GoogleError>;
    async fn refresh(&self, refresh_token: &str) -> Result<TokenGrant, GoogleError>;
    async fn revoke(&self, token: &str) -> Result<(), GoogleError>;
    async fn identity(&self, access: &str) -> Result<Identity, GoogleError>;
    /// `GET dataTypes/{t}/dataPoints:reconcile`, filter `{t}.date >= from`.
    async fn daily(
        &self,
        access: &str,
        t: DailyType,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError>;
    /// `POST dataTypes/{t}/dataPoints:dailyRollUp`, civil days `[from, to)`, 1-day windows.
    async fn daily_rollup(
        &self,
        access: &str,
        t: RollupType,
        from: NaiveDate,
        to: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError>;
    /// `GET dataTypes/steps/dataPoints:reconcile`, civil start time in `[from, to)`.
    async fn steps(
        &self,
        access: &str,
        from: NaiveDate,
        to: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<StepInterval>, GoogleError>;
    /// `POST dataTypes/heart-rate/dataPoints:rollUp`, 300 s windows over `[start, end)` (unix s,
    /// at most 14 days).
    async fn heart_rate(
        &self,
        access: &str,
        start: i64,
        end: i64,
        page: Option<&str>,
    ) -> Result<Page<HrBucket>, GoogleError>;
    /// `GET dataTypes/sleep/dataPoints:reconcile`, civil end date `>= from`, 25 per page.
    async fn sleep(
        &self,
        access: &str,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<SleepRecord>, GoogleError>;
}

/// The consent page URL. Local; no request is made.
pub fn authorize_url(cfg: &GoogleConfig, state: &str) -> String {
    let scopes: Vec<&str> = Scope::ALL.iter().map(|s| s.url()).collect();
    let mut url = Url::parse(&cfg.auth_url).expect("auth url is validated at startup");
    url.query_pairs_mut()
        .append_pair("client_id", &cfg.client_id)
        .append_pair("redirect_uri", &cfg.redirect_uri())
        .append_pair("response_type", "code")
        .append_pair("scope", &scopes.join(" "))
        .append_pair("access_type", "offline")
        .append_pair("prompt", "consent")
        .append_pair("include_granted_scopes", "true")
        .append_pair("state", state);
    url.into()
}

pub const HEART_RATE_WINDOW_SECS: i64 = 300;
pub const SLEEP_PAGE_SIZE: u32 = 25;
const STEPS_PAGE_SIZE: u32 = 10_000;
const ROLLUP_PAGE_SIZE: u32 = 90;
const HR_PAGE_SIZE: u32 = 1440;

/// The real client.
pub struct GoogleClient {
    http: Client,
    cfg: GoogleConfig,
}

impl GoogleClient {
    pub fn new(cfg: GoogleConfig) -> Self {
        let http = Client::builder()
            .timeout(std::time::Duration::from_secs(30))
            .user_agent(concat!("basal/", env!("CARGO_PKG_VERSION")))
            .build()
            .expect("building the http client");
        Self { http, cfg }
    }

    fn data_url(&self, path: &str, method: &str) -> String {
        format!(
            "{}/users/me/dataTypes/{path}/dataPoints{method}",
            self.cfg.api_base
        )
    }

    async fn token_request(&self, form: &[(&str, &str)]) -> Result<TokenGrant, GoogleError> {
        let res = self
            .http
            .post(&self.cfg.token_url)
            .form(form)
            .send()
            .await
            .map_err(network)?;
        let status = res.status();
        let body = res.text().await.map_err(network)?;
        if !status.is_success() {
            return Err(oauth_error(status.as_u16(), &body));
        }
        serde_json::from_str(&body).map_err(|e| GoogleError::Other(format!("token response: {e}")))
    }

    async fn get(
        &self,
        access: &str,
        url: &str,
        query: &[(&str, String)],
        scope: Option<Scope>,
    ) -> Result<Value, GoogleError> {
        let req = self.http.get(url).query(query);
        self.send(req, access, scope).await
    }

    async fn post(
        &self,
        access: &str,
        url: &str,
        body: &Value,
        scope: Option<Scope>,
    ) -> Result<Value, GoogleError> {
        let req = self.http.post(url).json(body);
        self.send(req, access, scope).await
    }

    async fn send(
        &self,
        req: reqwest::RequestBuilder,
        access: &str,
        scope: Option<Scope>,
    ) -> Result<Value, GoogleError> {
        let res = req
            .bearer_auth(access)
            .header("accept", "application/json")
            .send()
            .await
            .map_err(network)?;
        let status = res.status();
        let body = res.text().await.map_err(network)?;
        if status != StatusCode::OK {
            return Err(api_error(status.as_u16(), &body, scope));
        }
        serde_json::from_str(&body).map_err(|e| GoogleError::Other(format!("response json: {e}")))
    }
}

fn network(e: reqwest::Error) -> GoogleError {
    // Without the URL: query strings hold nothing secret, but keep logs short and uniform.
    GoogleError::Network(e.without_url().to_string())
}

fn page_query(page: Option<&str>, size: u32) -> Vec<(&'static str, String)> {
    let mut q = vec![("pageSize", size.to_string())];
    if let Some(p) = page {
        q.push(("pageToken", p.to_string()));
    }
    q
}

#[async_trait]
impl HealthApi for GoogleClient {
    async fn exchange_code(&self, code: &str) -> Result<TokenGrant, GoogleError> {
        let redirect = self.cfg.redirect_uri();
        self.token_request(&[
            ("code", code),
            ("client_id", &self.cfg.client_id),
            ("client_secret", &self.cfg.client_secret),
            ("redirect_uri", &redirect),
            ("grant_type", "authorization_code"),
        ])
        .await
    }

    async fn refresh(&self, refresh_token: &str) -> Result<TokenGrant, GoogleError> {
        self.token_request(&[
            ("client_id", &self.cfg.client_id),
            ("client_secret", &self.cfg.client_secret),
            ("refresh_token", refresh_token),
            ("grant_type", "refresh_token"),
        ])
        .await
    }

    async fn revoke(&self, token: &str) -> Result<(), GoogleError> {
        let res = self
            .http
            .post(&self.cfg.revoke_url)
            .form(&[("token", token)])
            .send()
            .await
            .map_err(network)?;
        let status = res.status();
        if status.is_success() {
            Ok(())
        } else {
            Err(oauth_error(
                status.as_u16(),
                &res.text().await.unwrap_or_default(),
            ))
        }
    }

    async fn identity(&self, access: &str) -> Result<Identity, GoogleError> {
        let url = format!("{}/users/me/identity", self.cfg.api_base);
        let v = self.get(access, &url, &[], None).await?;
        serde_json::from_value(v).map_err(|e| GoogleError::Other(format!("identity: {e}")))
    }

    async fn daily(
        &self,
        access: &str,
        t: DailyType,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError> {
        let mut q = page_query(page, STEPS_PAGE_SIZE);
        q.push(("filter", daily_filter(t, from)));
        let v = self
            .get(
                access,
                &self.data_url(t.path(), ":reconcile"),
                &q,
                Some(Scope::HealthMetrics),
            )
            .await?;
        parse_daily(t, &v)
    }

    async fn daily_rollup(
        &self,
        access: &str,
        t: RollupType,
        from: NaiveDate,
        to: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<DailyValue>, GoogleError> {
        let body = daily_rollup_body(from, to, page);
        let v = self
            .post(
                access,
                &self.data_url(t.path(), ":dailyRollUp"),
                &body,
                Some(Scope::Activity),
            )
            .await?;
        parse_daily_rollup(t, &v)
    }

    async fn steps(
        &self,
        access: &str,
        from: NaiveDate,
        to: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<StepInterval>, GoogleError> {
        let mut q = page_query(page, STEPS_PAGE_SIZE);
        q.push(("filter", steps_filter(from, to)));
        let v = self
            .get(
                access,
                &self.data_url("steps", ":reconcile"),
                &q,
                Some(Scope::Activity),
            )
            .await?;
        parse_steps(&v)
    }

    async fn heart_rate(
        &self,
        access: &str,
        start: i64,
        end: i64,
        page: Option<&str>,
    ) -> Result<Page<HrBucket>, GoogleError> {
        let body = heart_rate_body(start, end, page);
        let v = self
            .post(
                access,
                &self.data_url("heart-rate", ":rollUp"),
                &body,
                Some(Scope::HealthMetrics),
            )
            .await?;
        parse_heart_rate(&v)
    }

    async fn sleep(
        &self,
        access: &str,
        from: NaiveDate,
        page: Option<&str>,
    ) -> Result<Page<SleepRecord>, GoogleError> {
        let mut q = page_query(page, SLEEP_PAGE_SIZE);
        q.push(("filter", sleep_filter(from)));
        let v = self
            .get(
                access,
                &self.data_url("sleep", ":reconcile"),
                &q,
                Some(Scope::Sleep),
            )
            .await?;
        parse_sleep(&v)
    }
}

// ---- request builders (pure, tested) ----

/// Filters use snake_case type names; `-` in a filter is a 400.
pub fn daily_filter(t: DailyType, from: NaiveDate) -> String {
    format!("{}.date >= \"{from}\"", t.path().replace('-', "_"))
}

pub fn steps_filter(from: NaiveDate, to: NaiveDate) -> String {
    format!(
        "steps.interval.civil_start_time >= \"{from}\" AND steps.interval.civil_start_time < \"{to}\""
    )
}

pub fn sleep_filter(from: NaiveDate) -> String {
    format!("sleep.interval.civil_end_time >= \"{from}\"")
}

fn civil_json(d: NaiveDate) -> Value {
    use chrono::Datelike;
    // Plain numbers: serde never zero-pads, which Google would reject as octal.
    json!({ "date": { "year": d.year(), "month": d.month(), "day": d.day() }, "time": {} })
}

pub fn daily_rollup_body(from: NaiveDate, to: NaiveDate, page: Option<&str>) -> Value {
    let mut body = json!({
        "range": { "start": civil_json(from), "end": civil_json(to) },
        "windowSizeDays": 1,
        "pageSize": ROLLUP_PAGE_SIZE,
    });
    if let Some(p) = page {
        body["pageToken"] = p.into();
    }
    body
}

pub fn heart_rate_body(start: i64, end: i64, page: Option<&str>) -> Value {
    let ts = |s: i64| {
        DateTime::from_timestamp(s, 0)
            .expect("in range")
            .format("%Y-%m-%dT%H:%M:%SZ")
            .to_string()
    };
    let mut body = json!({
        "range": { "startTime": ts(start), "endTime": ts(end) },
        "windowSize": format!("{HEART_RATE_WINDOW_SECS}s"),
        "pageSize": HR_PAGE_SIZE,
    });
    if let Some(p) = page {
        body["pageToken"] = p.into();
    }
    body
}

// ---- error mapping (pure, tested) ----

#[derive(Deserialize, Default)]
struct ErrorEnvelope {
    #[serde(default)]
    error: ErrorBody,
}

#[derive(Deserialize, Default)]
struct ErrorBody {
    #[serde(default)]
    message: String,
    #[serde(default)]
    status: String,
    #[serde(default)]
    details: Vec<ErrorDetail>,
}

#[derive(Deserialize, Default)]
struct ErrorDetail {
    #[serde(default)]
    reason: String,
}

/// Maps a non-200 Health API response. `scope` is the scope of the data type requested, so a
/// 403 `MISSING_OAUTH_SCOPE` names it without parsing Google's metadata.
pub fn api_error(status: u16, body: &str, scope: Option<Scope>) -> GoogleError {
    let env: ErrorEnvelope = serde_json::from_str(body).unwrap_or_default();
    let e = env.error;
    let has_reason = |r: &str| e.details.iter().any(|d| d.reason == r) || e.message.contains(r);
    match status {
        401 => GoogleError::Unauthorized,
        429 => GoogleError::RateLimited,
        503 | 504 => GoogleError::Unavailable,
        400 if has_reason("ACCOUNT_NOT_LINKED") => GoogleError::AccountNotLinked,
        403 if has_reason("MISSING_OAUTH_SCOPE") => match scope {
            Some(s) => GoogleError::MissingScope(s),
            None => GoogleError::Other("403 MISSING_OAUTH_SCOPE".into()),
        },
        _ => {
            let reason = e
                .details
                .iter()
                .map(|d| d.reason.as_str())
                .find(|r| !r.is_empty())
                .unwrap_or(&e.status);
            GoogleError::Other(format!("{status} {reason}"))
        }
    }
}

/// Maps a non-2xx OAuth token/revoke response (`{"error": "invalid_grant", ...}`).
pub fn oauth_error(status: u16, body: &str) -> GoogleError {
    let code = serde_json::from_str::<Value>(body)
        .ok()
        .and_then(|v| v.get("error").and_then(Value::as_str).map(str::to_owned))
        .unwrap_or_default();
    match (status, code.as_str()) {
        (_, "invalid_grant") => GoogleError::InvalidGrant,
        (429, _) => GoogleError::RateLimited,
        (500..=599, _) => GoogleError::Unavailable,
        _ => GoogleError::Other(format!("oauth {status} {code}")),
    }
}

// ---- response parsing (pure, tested against fixtures) ----

/// A JSON number, or an int64/double sent as a string.
fn flex_f64(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.parse().ok(),
        _ => None,
    }
}

fn flex_i64(v: &Value) -> Option<i64> {
    match v {
        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|f| f.round() as i64)),
        Value::String(s) => s.parse().ok(),
        _ => None,
    }
}

fn bad(what: &str) -> GoogleError {
    GoogleError::Other(format!("unexpected response shape: {what}"))
}

fn next_token(v: &Value) -> Option<String> {
    v.get("nextPageToken")
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty())
        .map(str::to_owned)
}

/// The data point list. `reconcile` documents `dataPoints`; the alternate key is accepted
/// in case the reconciled stream names it after `ReconciledDataPoint`.
fn points<'a>(v: &'a Value, key: &str) -> &'a [Value] {
    v.get(key)
        .or_else(|| v.get("reconciledDataPoints"))
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
}

fn civil_date(v: &Value) -> Option<NaiveDate> {
    let n = |k: &str| v.get(k).and_then(flex_i64);
    NaiveDate::from_ymd_opt(
        i32::try_from(n("year")?).ok()?,
        u32::try_from(n("month")?).ok()?,
        u32::try_from(n("day")?).ok()?,
    )
}

/// `"-14400s"`, `"19800s"`, `"0s"` (fractions allowed).
pub fn parse_offset(s: &str) -> Option<i32> {
    let secs: f64 = s.strip_suffix('s')?.parse().ok()?;
    Some(secs.round() as i32)
}

fn rfc3339(s: &str) -> Option<i64> {
    DateTime::parse_from_rfc3339(s).ok().map(|d| d.timestamp())
}

pub fn parse_daily(t: DailyType, v: &Value) -> Result<Page<DailyValue>, GoogleError> {
    let items = points(v, "dataPoints")
        .iter()
        .filter_map(|p| {
            let inner = p.get(t.json_key())?;
            Some(DailyValue {
                date: civil_date(inner.get("date")?)?,
                value: t.value(inner)?,
            })
        })
        .collect();
    Ok(Page {
        items,
        next_page_token: next_token(v),
    })
}

pub fn parse_daily_rollup(t: RollupType, v: &Value) -> Result<Page<DailyValue>, GoogleError> {
    let items = points(v, "rollupDataPoints")
        .iter()
        .filter_map(|p| {
            Some(DailyValue {
                date: civil_date(p.pointer("/civilStartTime/date")?)?,
                value: t.value(p)?,
            })
        })
        .collect();
    Ok(Page {
        items,
        next_page_token: next_token(v),
    })
}

pub fn parse_steps(v: &Value) -> Result<Page<StepInterval>, GoogleError> {
    let mut items = Vec::new();
    for p in points(v, "dataPoints") {
        let Some(steps) = p.get("steps") else {
            continue;
        };
        let iv = steps.get("interval").ok_or_else(|| bad("steps.interval"))?;
        let civil = iv
            .get("civilStartTime")
            .ok_or_else(|| bad("civilStartTime"))?;
        let date = civil
            .get("date")
            .and_then(civil_date)
            .ok_or_else(|| bad("civil date"))?;
        let hour = civil
            .pointer("/time/hours")
            .and_then(flex_i64)
            .unwrap_or(0)
            .clamp(0, 23) as u32;
        let end_utc = iv
            .get("endTime")
            .and_then(Value::as_str)
            .and_then(rfc3339)
            .ok_or_else(|| bad("endTime"))?;
        let utc_offset_s = iv
            .get("startUtcOffset")
            .and_then(Value::as_str)
            .and_then(parse_offset)
            .unwrap_or(0);
        items.push(StepInterval {
            end_utc,
            utc_offset_s,
            date,
            hour,
            count: steps.get("count").and_then(flex_i64).unwrap_or(0),
        });
    }
    Ok(Page {
        items,
        next_page_token: next_token(v),
    })
}

pub fn parse_heart_rate(v: &Value) -> Result<Page<HrBucket>, GoogleError> {
    let items = points(v, "rollupDataPoints")
        .iter()
        .filter_map(|p| {
            let hr = p.get("heartRate")?;
            Some(HrBucket {
                start_utc: rfc3339(p.get("startTime")?.as_str()?)?,
                avg: hr.get("beatsPerMinuteAvg").and_then(flex_f64)?,
                min: hr.get("beatsPerMinuteMin").and_then(flex_i64)?,
                max: hr.get("beatsPerMinuteMax").and_then(flex_i64)?,
            })
        })
        .collect();
    Ok(Page {
        items,
        next_page_token: next_token(v),
    })
}

fn stage_name(t: &str) -> Option<&'static str> {
    Some(match t {
        "AWAKE" => "awake",
        "LIGHT" => "light",
        "DEEP" => "deep",
        "REM" => "rem",
        "ASLEEP" => "asleep",
        "RESTLESS" => "restless",
        _ => return None,
    })
}

pub fn parse_sleep(v: &Value) -> Result<Page<SleepRecord>, GoogleError> {
    let mut items = Vec::new();
    for p in points(v, "dataPoints") {
        let Some(s) = p.get("sleep") else { continue };
        let id = p
            .get("dataPointName")
            .or_else(|| p.get("name"))
            .and_then(Value::as_str)
            .ok_or_else(|| bad("sleep dataPointName"))?
            .to_owned();
        let iv = s.get("interval").ok_or_else(|| bad("sleep.interval"))?;
        let time = |k: &str| iv.get(k).and_then(Value::as_str).and_then(rfc3339);
        let offset = |k: &str| {
            iv.get(k)
                .and_then(Value::as_str)
                .and_then(parse_offset)
                .unwrap_or(0)
        };
        let start_utc = time("startTime").ok_or_else(|| bad("sleep startTime"))?;
        let end_utc = time("endTime").ok_or_else(|| bad("sleep endTime"))?;
        let (start_offset_s, end_offset_s) = (offset("startUtcOffset"), offset("endUtcOffset"));
        let date = iv
            .pointer("/civilEndTime/date")
            .and_then(civil_date)
            .or_else(|| {
                DateTime::from_timestamp(end_utc + i64::from(end_offset_s), 0)
                    .map(|d| d.date_naive())
            })
            .ok_or_else(|| bad("sleep end date"))?;
        let kind = match s.get("type").and_then(Value::as_str) {
            Some("CLASSIC") => SleepKind::Classic,
            _ => SleepKind::Stages,
        };
        let segments: Vec<SleepSegment> = s
            .get("stages")
            .and_then(Value::as_array)
            .map_or(&[][..], Vec::as_slice)
            .iter()
            .filter_map(|st| {
                Some(SleepSegment {
                    start_utc: rfc3339(st.get("startTime")?.as_str()?)?,
                    end_utc: rfc3339(st.get("endTime")?.as_str()?)?,
                    stage: stage_name(st.get("type")?.as_str()?)?,
                })
            })
            .collect();
        let meta = s.get("metadata");
        let flag = |k: &str| meta.and_then(|m| m.get(k)).and_then(Value::as_bool);
        let sum = |k: &str| s.get("summary").and_then(|m| m.get(k)).and_then(flex_i64);
        let seg_min = |pred: &dyn Fn(&str) -> bool| {
            segments
                .iter()
                .filter(|g| pred(g.stage))
                .map(|g| (g.end_utc - g.start_utc) / 60)
                .sum::<i64>()
        };
        let in_bed_min = sum("minutesInSleepPeriod").unwrap_or((end_utc - start_utc) / 60);
        let asleep_min = sum("minutesAsleep").unwrap_or_else(|| seg_min(&|st| st != "awake"));
        items.push(SleepRecord {
            id,
            date,
            start_utc,
            start_offset_s,
            end_utc,
            end_offset_s,
            kind,
            is_main: flag("mainSleep").or(flag("main")).unwrap_or(false),
            processed: flag("processed").unwrap_or(true),
            in_bed_min,
            asleep_min,
            awake_min: sum("minutesAwake").unwrap_or((in_bed_min - asleep_min).max(0)),
            minutes_to_fall_asleep: sum("minutesToFallAsleep"),
            segments,
        });
    }
    Ok(Page {
        items,
        next_page_token: next_token(v),
    })
}

/// Civil hour of a unix time at an offset; used by the fake server tests and the stub.
pub fn civil_hour(utc: i64, offset_s: i32) -> (NaiveDate, u32) {
    let d = DateTime::from_timestamp(utc + i64::from(offset_s), 0).expect("in range");
    (d.date_naive(), d.hour())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> Value {
        let path = format!(
            "{}/tests/fixtures/google/{name}",
            env!("CARGO_MANIFEST_DIR")
        );
        serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap()
    }

    fn d(y: i32, m: u32, day: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(y, m, day).unwrap()
    }

    #[test]
    fn daily_types_parse_from_fixtures() {
        for (t, file, value) in [
            (DailyType::RestingHr, "daily_resting_heart_rate.json", 58.0),
            (DailyType::Hrv, "daily_heart_rate_variability.json", 72.5),
            (DailyType::Spo2, "daily_oxygen_saturation.json", 96.2),
            (
                DailyType::BreathingRate,
                "daily_respiratory_rate.json",
                14.8,
            ),
        ] {
            let page = parse_daily(t, &fixture(file)).unwrap();
            assert_eq!(
                page.items[0],
                DailyValue {
                    date: d(2026, 12, 13),
                    value
                },
                "{file}"
            );
            assert_eq!(page.items.len(), 2, "{file}");
        }
        let page = parse_daily(
            DailyType::RestingHr,
            &fixture("daily_resting_heart_rate.json"),
        )
        .unwrap();
        assert_eq!(page.next_page_token.as_deref(), Some("page-2"));
        let temp = parse_daily(
            DailyType::SkinTemp,
            &fixture("daily_sleep_temperature_derivations.json"),
        )
        .unwrap();
        assert!((temp.items[0].value - 0.2).abs() < 1e-9);
        assert_eq!(temp.next_page_token, None, "empty token means last page");
    }

    #[test]
    fn rollups_parse_and_convert_units() {
        let steps =
            parse_daily_rollup(RollupType::Steps, &fixture("steps_daily_rollup.json")).unwrap();
        assert_eq!(
            steps.items,
            vec![
                DailyValue {
                    date: d(2026, 7, 28),
                    value: 8430.0
                },
                DailyValue {
                    date: d(2026, 7, 29),
                    value: 10211.0
                },
            ]
        );
        let dist = parse_daily_rollup(RollupType::Distance, &fixture("distance_daily_rollup.json"))
            .unwrap();
        assert_eq!(dist.items[0].value, 6200.0, "millimetres to metres");
    }

    #[test]
    fn steps_intervals_keep_civil_hour_and_offset() {
        let page = parse_steps(&fixture("steps_reconcile.json")).unwrap();
        assert_eq!(page.items.len(), 2);
        assert_eq!(
            page.items[0],
            StepInterval {
                end_utc: 1_772_608_020,
                utc_offset_s: 0,
                date: d(2026, 3, 4),
                hour: 7,
                count: 40,
            }
        );
        assert_eq!(page.items[1].utc_offset_s, -14400);
        assert_eq!(page.items[1].hour, 3);
    }

    #[test]
    fn heart_rate_rollup_parses() {
        let page = parse_heart_rate(&fixture("heart_rate_rollup.json")).unwrap();
        assert_eq!(
            page.items[0],
            HrBucket {
                start_utc: 1_785_312_000,
                avg: 61.4,
                min: 55,
                max: 70
            }
        );
        assert_eq!(page.next_page_token.as_deref(), Some("hr-2"));
    }

    #[test]
    fn sleep_sessions_parse() {
        let page = parse_sleep(&fixture("sleep_reconcile.json")).unwrap();
        let s = &page.items[0];
        assert_eq!(s.id, "users/me/dataTypes/sleep/dataPoints/111");
        assert_eq!(s.date, d(2026, 12, 14));
        assert_eq!(s.kind, SleepKind::Stages);
        assert!(s.is_main && s.processed);
        assert_eq!((s.in_bed_min, s.asleep_min, s.awake_min), (450, 432, 18));
        assert_eq!(s.minutes_to_fall_asleep, Some(6));
        assert_eq!((s.start_offset_s, s.end_offset_s), (19800, 19800));
        assert_eq!(s.segments.len(), 4);
        assert_eq!(s.segments[0].stage, "light");
        // Classic, flagged with the `main` spelling, still processing, no summary.
        let c = &page.items[1];
        assert_eq!(c.kind, SleepKind::Classic);
        assert!(c.is_main);
        assert!(!c.processed);
        assert_eq!(c.in_bed_min, 60);
        assert_eq!(c.asleep_min, 50, "falls back to non-awake segments");
        assert_eq!(c.minutes_to_fall_asleep, None);
        assert_eq!(page.next_page_token.as_deref(), Some("sleep-2"));
    }

    #[test]
    fn identity_and_token_parse() {
        let id: Identity = serde_json::from_value(fixture("identity.json")).unwrap();
        assert_eq!(id.health_user_id, "111111256096816351");
        let t: TokenGrant = serde_json::from_value(fixture("token.json")).unwrap();
        assert_eq!(t.expires_in, 3599);
        assert_eq!(t.refresh_token_expires_in, Some(604799));
        assert_eq!(Scope::parse_granted(&t.scope), Scope::ALL.to_vec());
        assert!(!format!("{t:?}").contains("ya29"));
    }

    #[test]
    fn errors_map() {
        let body = |f: &str| fixture(f).to_string();
        assert_eq!(
            api_error(400, &body("error_account_not_linked.json"), None),
            GoogleError::AccountNotLinked
        );
        assert_eq!(
            api_error(403, &body("error_missing_scope.json"), Some(Scope::Sleep)),
            GoogleError::MissingScope(Scope::Sleep)
        );
        assert_eq!(
            api_error(401, &body("error_unauthenticated.json"), None),
            GoogleError::Unauthorized
        );
        assert_eq!(api_error(429, "", None), GoogleError::RateLimited);
        assert_eq!(api_error(503, "", None), GoogleError::Unavailable);
        assert_eq!(api_error(504, "<html>", None), GoogleError::Unavailable);
        assert_eq!(
            api_error(
                400,
                r#"{"error":{"status":"INVALID_ARGUMENT","details":[{"reason":"INVALID_DATA_POINT_FILTER"}]}}"#,
                None
            ),
            GoogleError::Other("400 INVALID_DATA_POINT_FILTER".into())
        );
        assert_eq!(
            oauth_error(400, &body("oauth_invalid_grant.json")),
            GoogleError::InvalidGrant
        );
        assert_eq!(oauth_error(503, ""), GoogleError::Unavailable);
        assert_eq!(
            oauth_error(401, r#"{"error":"invalid_client"}"#),
            GoogleError::Other("oauth 401 invalid_client".into())
        );
    }

    #[test]
    fn request_builders() {
        assert_eq!(
            daily_filter(DailyType::Hrv, d(2026, 8, 5)),
            "daily_heart_rate_variability.date >= \"2026-08-05\""
        );
        assert_eq!(
            steps_filter(d(2026, 3, 4), d(2026, 3, 6)),
            "steps.interval.civil_start_time >= \"2026-03-04\" AND steps.interval.civil_start_time < \"2026-03-06\""
        );
        assert_eq!(
            sleep_filter(d(2026, 12, 1)),
            "sleep.interval.civil_end_time >= \"2026-12-01\""
        );
        let body = daily_rollup_body(d(2026, 8, 5), d(2026, 8, 9), Some("p2")).to_string();
        assert!(
            body.contains(r#""date":{"day":5,"month":8,"year":2026}"#),
            "{body}"
        );
        assert!(!body.contains(":08") && !body.contains(":05"), "{body}");
        assert!(body.contains(r#""windowSizeDays":1"#) && body.contains(r#""pageToken":"p2""#));
        let hr = heart_rate_body(1_785_283_200, 1_785_369_600, None);
        assert_eq!(hr["range"]["startTime"], "2026-07-29T00:00:00Z");
        assert_eq!(hr["windowSize"], "300s");
        assert!(hr.get("pageToken").is_none());
        assert_eq!(parse_offset("-14400s"), Some(-14400));
        assert_eq!(parse_offset("0s"), Some(0));
        assert_eq!(parse_offset("19800.5s"), Some(19801));
        assert_eq!(parse_offset("19800"), None);
    }

    #[test]
    fn authorize_url_has_the_documented_params() {
        let cfg = crate::test_util::google_config();
        let url = Url::parse(&authorize_url(&cfg, "st4te")).unwrap();
        let q: std::collections::HashMap<_, _> = url.query_pairs().into_owned().collect();
        assert_eq!(url.host_str(), Some("accounts.google.com"));
        assert_eq!(q["redirect_uri"], "https://basal.test/api/google/callback");
        assert_eq!(q["access_type"], "offline");
        assert_eq!(q["prompt"], "consent");
        assert_eq!(q["include_granted_scopes"], "true");
        assert_eq!(q["response_type"], "code");
        assert_eq!(q["state"], "st4te");
        assert_eq!(Scope::parse_granted(&q["scope"]), Scope::ALL.to_vec());
    }
}
