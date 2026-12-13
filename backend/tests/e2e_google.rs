//! End to end: the real server and the REAL Google client against the fake Google in
//! `tests/support/fake_google.rs`, over real HTTP. Expected values come from the seed table
//! at the top of that file. The fake runs at UTC+05:30 and answers one 401 and one 429, so
//! the civil-date handling, the refresh path and the retry path all go over the wire.

#[path = "support/fake_google.rs"]
mod fake_google;

use std::{net::SocketAddr, sync::Arc, time::Duration};

use backend::{app::build_app, config::Config, db, state::AppState, users};
use chrono::{Days, Utc};
use reqwest::{Client, StatusCode, redirect::Policy};
use serde_json::{Value, json};

const EMAIL: &str = "e2e@basal.test";
const PASSWORD: &str = "e2e-password-123";
const TABLES: [&str; 5] = [
    "daily_metrics",
    "hourly_steps",
    "heart_rate_5min",
    "sleep_sessions",
    "sleep_segments",
];

const OFFSET: i32 = 19_800;

struct Server {
    fake: Arc<fake_google::Fake>,
    base: String,
    http: Client,
    token: String,
    db_path: std::path::PathBuf,
    _tmp: tempfile::TempDir,
}

impl Server {
    async fn get(&self, path: &str) -> Value {
        let res = self
            .http
            .get(format!("{}{path}", self.base))
            .bearer_auth(&self.token)
            .send()
            .await
            .unwrap();
        assert_eq!(res.status(), StatusCode::OK, "{path}");
        res.json().await.unwrap()
    }

    async fn post(&self, path: &str) -> (StatusCode, Value) {
        let res = self
            .http
            .post(format!("{}{path}", self.base))
            .bearer_auth(&self.token)
            .send()
            .await
            .unwrap();
        (res.status(), res.json().await.unwrap())
    }

    async fn wait_for_sync(&self) -> Value {
        for _ in 0..600 {
            let c = self.get("/api/connection").await;
            if c["syncing"] == false && !c["last_sync_at"].is_null() {
                return c;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        panic!("sync did not finish");
    }

    fn counts(&self) -> Vec<i64> {
        let c = rusqlite::Connection::open(&self.db_path).unwrap();
        TABLES
            .iter()
            .map(|t| {
                c.query_row(&format!("SELECT COUNT(*) FROM {t}"), [], |r| r.get(0))
                    .unwrap()
            })
            .collect()
    }
}

async fn start() -> Server {
    let (fake, fake_state) = fake_google::spawn(
        "127.0.0.1:0".parse().unwrap(),
        fake_google::Options {
            utc_offset_s: OFFSET,
            faults: true,
        },
    )
    .await;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let tmp = tempfile::tempdir().unwrap();
    let db_path = tmp.path().join("e2e.db");
    let vars: Vec<(&str, String)> = vec![
        ("DATABASE_PATH", db_path.to_str().unwrap().into()),
        ("COOKIE_SECURE", "false".into()),
        ("GOOGLE_CLIENT_ID", "e2e-client".into()),
        ("GOOGLE_CLIENT_SECRET", "e2e-secret".into()),
        ("PUBLIC_URL", format!("http://{addr}")),
        (
            "TOKEN_ENCRYPTION_KEY",
            "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=".into(),
        ),
        ("GOOGLE_AUTH_URL", format!("http://{fake}/o/oauth2/v2/auth")),
        ("GOOGLE_TOKEN_URL", format!("http://{fake}/token")),
        ("GOOGLE_REVOKE_URL", format!("http://{fake}/revoke")),
        ("GOOGLE_API_BASE", format!("http://{fake}/v4")),
    ];
    let config =
        Config::from_lookup(|key| vars.iter().find(|(k, _)| *k == key).map(|(_, v)| v.clone()))
            .unwrap();
    let pool = db::open(&config.database_path).await.unwrap();
    users::create(&pool, EMAIL, PASSWORD).await.unwrap();
    let app = build_app(AppState::new(pool, config));
    tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<SocketAddr>(),
        )
        .await
        .unwrap()
    });

    let http = Client::builder().redirect(Policy::none()).build().unwrap();
    let base = format!("http://{addr}");
    let res = http
        .post(format!("{base}/api/auth/token"))
        .json(&json!({ "email": EMAIL, "password": PASSWORD }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    let token = res.json::<Value>().await.unwrap()["token"]
        .as_str()
        .unwrap()
        .to_string();
    Server {
        fake: fake_state,
        base,
        http,
        token,
        db_path,
        _tmp: tmp,
    }
}

/// Follows redirects by hand until the `basal://` app redirect and returns it.
async fn follow_to_app(http: &Client, mut url: String) -> String {
    for _ in 0..5 {
        if url.starts_with("basal://") {
            return url;
        }
        let res = http.get(&url).send().await.unwrap();
        assert_eq!(res.status(), StatusCode::FOUND, "{url}");
        url = res.headers()["location"].to_str().unwrap().to_string();
    }
    panic!("too many redirects");
}

#[tokio::test]
async fn connect_sync_and_read_against_fake_google() {
    let s = start().await;
    assert_eq!(s.get("/api/connection").await["status"], "disconnected");

    let (status, body) = s.post("/api/google/connect").await;
    assert_eq!(status, StatusCode::OK);
    let authorize = body["authorize_url"].as_str().unwrap().to_string();
    let app_redirect = follow_to_app(&s.http, authorize).await;
    let ticket = app_redirect
        .strip_prefix("basal://oauth?status=pending&ticket=")
        .unwrap_or_else(|| panic!("{app_redirect}"));
    let res = s
        .http
        .post(format!("{}/api/google/complete", s.base))
        .bearer_auth(&s.token)
        .json(&json!({ "ticket": ticket }))
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(res.json::<Value>().await.unwrap()["status"], "connected");

    let c = s.wait_for_sync().await;
    assert_eq!(c["status"], "connected");
    assert_eq!(c["backfill_complete"], true);
    assert_eq!(c["last_sync_error"], Value::Null);
    assert_eq!(c["missing_scopes"], json!([]));
    use fake_google::Fake;
    assert_eq!(Fake::count(&s.fake.unauthorized_served), 1);
    assert_eq!(Fake::count(&s.fake.refresh_grants), 1, "401 -> one refresh");
    assert_eq!(Fake::count(&s.fake.rate_limited_served), 1, "429 retried");

    // The fake's "today" is the UTC date, as a civil date at +05:30.
    let today = Utc::now().date_naive();
    let t = s.get(&format!("/api/today?date={today}")).await;
    let vital = |m: &str| {
        t["vitals"]
            .as_array()
            .unwrap()
            .iter()
            .find(|v| v["metric"] == m)
            .unwrap()
            .clone()
    };
    assert_eq!(vital("hrv")["value"], 72.0);
    assert_eq!(vital("hrv")["verdict"], "above");
    assert_eq!(vital("hrv")["baseline_days"], 30);
    assert_eq!(
        vital("hrv")["observed"],
        json!({ "min": 58.0, "max": 72.0 })
    );
    assert_eq!(vital("resting_hr")["value"], 58.0);
    assert_eq!(vital("resting_hr")["verdict"], "below");
    assert_eq!(vital("spo2")["value"], 96.0);
    assert_eq!(vital("breathing_rate")["value"], 14.8);
    assert!((vital("skin_temp")["value"].as_f64().unwrap() - 0.2).abs() < 1e-9);
    assert_eq!(t["steps"]["count"], 8412);
    assert_eq!(t["steps"]["distance_m"], 6200);
    assert_eq!(t["steps"]["verdict"], "within");
    assert_eq!(t["steps"]["baseline_days"], 30);
    assert_eq!(
        t["steps"]["observed"],
        json!({ "min": 7000.0, "max": 9000.0 })
    );
    assert_eq!(t["last_sleep"]["asleep_min"], 432);
    assert!(
        t["recovery_score"]["value"].is_i64(),
        "{}",
        t["recovery_score"]
    );
    assert_eq!(t["recovery_score"]["label"], "Recovered");
    assert!(t["sleep_score"]["value"].is_i64());

    let sl = s.get(&format!("/api/sleep?date={today}")).await;
    let session = &sl["session"];
    assert_eq!(session["asleep_min"], 432);
    assert_eq!(session["in_bed_min"], 450);
    assert_eq!(session["kind"], "stages");
    assert_eq!(
        session["start"],
        format!("{}T23:30:00+05:30", today - Days::new(1))
    );
    assert_eq!(session["end"], format!("{today}T07:00:00+05:30"));
    assert_eq!(session["date"], today.to_string());
    assert_eq!(
        session["stages"],
        json!([
            { "stage": "awake", "minutes": 18 }, { "stage": "rem", "minutes": 95 },
            { "stage": "light", "minutes": 240 }, { "stage": "deep", "minutes": 97 },
        ])
    );
    assert_eq!(session["segments"].as_array().unwrap().len(), 4);

    let st = s.get(&format!("/api/steps?date={today}")).await;
    assert_eq!(st["count"], 8412);
    assert_eq!(st["verdict"], "within");
    assert_eq!(st["baseline_days"], 30);
    let hourly = st["hourly"].as_array().unwrap();
    assert_eq!(hourly[7], 612);
    assert_eq!(hourly.iter().filter_map(Value::as_i64).sum::<i64>(), 8412);

    let hr = s.get(&format!("/api/heart-rate?date={today}")).await;
    assert_eq!(hr["resting_hr"], 58.0);
    let buckets = hr["buckets"].as_array().unwrap();
    assert_eq!(
        buckets.len(),
        12,
        "civil midnight to 00:55 at +05:30, already past in UTC"
    );
    assert_eq!(buckets[0]["start"], format!("{today}T00:00:00+05:30"));

    let from = today - Days::new(13);
    let series = s
        .get(&format!("/api/series/hrv?from={from}&to={today}"))
        .await;
    let points = series["points"].as_array().unwrap();
    assert_eq!(points.len(), 14);
    assert_eq!(points[13]["value"], 72.0);
    assert_eq!(points[13]["typical_low"], 58.0);
    assert_eq!(points[13]["typical_high"], 62.0);
    assert!(points.iter().all(|p| !p["value"].is_null()));

    // A second sync re-reads the windows and leaves the row counts as they were.
    let before = s.counts();
    // Backfill reads sleep ending on or after D-90 = T-89: 90 of the 91 seeded nights.
    assert_eq!(before[3], 90);
    let (status, body) = s.post("/api/sync").await;
    assert_eq!(status, StatusCode::ACCEPTED);
    assert_eq!(body["status"], "started");
    let c = s.wait_for_sync().await;
    assert_eq!(c["last_sync_error"], Value::Null);
    assert_eq!(s.counts(), before);
}
