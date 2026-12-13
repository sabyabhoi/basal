//! Shared helpers for tests: `test_app().await.get("/api/healthz").await`.

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use axum::{
    Router,
    body::Body,
    http::{HeaderMap, Request, StatusCode, header},
};
use http_body_util::BodyExt;
use tempfile::TempDir;
use tower::ServiceExt;

use crate::{
    app::build_app,
    config::{Config, GoogleConfig},
    db,
    rate_limit::{LoginLimiter, ManualClock},
    state::AppState,
    sync::{Engine, Tuning, stub::StubHealthApi},
    users,
};

pub struct TestApp {
    pub router: Router,
    pub state: AppState,
    /// Set by `test_app_google`.
    pub stub: Option<Arc<StubHealthApi>>,
    /// Drives the login rate limiter; advance it to leave the window.
    pub clock: Arc<ManualClock>,
    // Dropping this deletes the database file.
    _tmp: TempDir,
}

pub struct TestResponse {
    pub status: StatusCode,
    pub headers: HeaderMap,
    pub body: String,
}

impl TestResponse {
    pub fn json(&self) -> serde_json::Value {
        serde_json::from_str(&self.body).expect("response body is not JSON")
    }

    /// Every `Set-Cookie` header, unparsed.
    pub fn set_cookies(&self) -> Vec<String> {
        self.headers
            .get_all(header::SET_COOKIE)
            .iter()
            .map(|v| v.to_str().unwrap().to_string())
            .collect()
    }

    /// The single `Set-Cookie` header, which must be for the `session` cookie.
    pub fn session_set_cookie(&self) -> String {
        let cookies = self.set_cookies();
        assert_eq!(cookies.len(), 1, "{cookies:?}");
        assert!(cookies[0].starts_with("session="), "{cookies:?}");
        cookies.into_iter().next().unwrap()
    }

    /// `session=<token>` as a client would send it back, taken from `Set-Cookie`.
    pub fn session_cookie_pair(&self) -> String {
        self.session_set_cookie()
            .split(';')
            .next()
            .unwrap()
            .to_string()
    }
}

/// Google config for tests: `https://basal.test`, a fixed key, Google's real endpoints
/// (never called: tests use the stub).
pub fn google_config() -> GoogleConfig {
    GoogleConfig {
        client_id: "test-client".into(),
        client_secret: "test-secret".into(),
        public_url: "https://basal.test".into(),
        token_key: [9; 32],
        auth_url: crate::config::DEFAULT_GOOGLE_AUTH_URL.into(),
        token_url: crate::config::DEFAULT_GOOGLE_TOKEN_URL.into(),
        revoke_url: crate::config::DEFAULT_GOOGLE_REVOKE_URL.into(),
        api_base: crate::config::DEFAULT_GOOGLE_API_BASE.into(),
    }
}

/// Retries and pacing at ~1 ms so tests stay fast.
pub fn fast_tuning() -> Tuning {
    Tuning {
        pacing: Duration::from_millis(1),
        backoff: [Duration::from_millis(1); 3],
    }
}

/// App backed by a fresh temp-file database (migrated), with Google not configured.
pub async fn test_app() -> TestApp {
    test_app_with(|_| {}).await
}

/// Like `test_app`, with a chance to change the config first (e.g. `cookie_secure`).
pub async fn test_app_with(tweak: impl FnOnce(&mut Config)) -> TestApp {
    build(tweak, None, fast_tuning()).await
}

/// App with Google configured and the API replaced by `stub`.
pub async fn test_app_google(stub: StubHealthApi) -> TestApp {
    test_app_google_tuned(stub, fast_tuning()).await
}

/// Like `test_app_google`, with explicit pacing and backoff.
pub async fn test_app_google_tuned(stub: StubHealthApi, tuning: Tuning) -> TestApp {
    build(
        |c| c.google = Some(google_config()),
        Some(Arc::new(stub)),
        tuning,
    )
    .await
}

async fn build(
    tweak: impl FnOnce(&mut Config),
    stub: Option<Arc<StubHealthApi>>,
    tuning: Tuning,
) -> TestApp {
    let tmp = tempfile::tempdir().unwrap();
    let mut config = Config {
        addr: "127.0.0.1:0".parse().unwrap(),
        database_path: tmp.path().join("test.db"),
        cookie_secure: true,
        google: None,
        sync_interval: Duration::from_secs(1800),
    };
    tweak(&mut config);
    let db = db::open(&config.database_path).await.unwrap();
    let clock = ManualClock::new();
    let google = match (&config.google, &stub) {
        (Some(g), Some(stub)) => Some(Engine::new(db.clone(), g.clone(), stub.clone(), tuning)),
        _ => None,
    };
    let state = AppState {
        db,
        config: Arc::new(config),
        login_limiter: Arc::new(Mutex::new(LoginLimiter::new(clock.clone()))),
        google,
    };
    TestApp {
        router: build_app(state.clone()),
        state,
        stub,
        clock,
        _tmp: tmp,
    }
}

impl TestApp {
    pub async fn get(&self, uri: &str) -> TestResponse {
        self.request(Request::get(uri).body(Body::empty()).unwrap())
            .await
    }

    pub async fn get_with_cookie(&self, uri: &str, cookie: &str) -> TestResponse {
        self.request(
            Request::get(uri)
                .header(header::COOKIE, cookie)
                .body(Body::empty())
                .unwrap(),
        )
        .await
    }

    /// POST with a JSON body and any extra headers (cookies, `Origin`, `X-Forwarded-For`...).
    pub async fn post_json(
        &self,
        uri: &str,
        body: &serde_json::Value,
        headers: &[(&str, &str)],
    ) -> TestResponse {
        let mut req = Request::post(uri).header(header::CONTENT_TYPE, "application/json");
        for (name, value) in headers {
            req = req.header(*name, *value);
        }
        self.request(req.body(Body::from(body.to_string())).unwrap())
            .await
    }

    pub async fn create_user(&self, email: &str, password: &str) -> users::User {
        users::create(&self.state.db, email, password)
            .await
            .unwrap()
    }

    pub async fn login(&self, email: &str, password: &str) -> TestResponse {
        self.login_from(email, password, None).await
    }

    /// Login as seen from `ip` (via `X-Forwarded-For`), `None` for no forwarded address.
    pub async fn login_from(&self, email: &str, password: &str, ip: Option<&str>) -> TestResponse {
        let body = serde_json::json!({ "email": email, "password": password });
        let headers: Vec<(&str, &str)> = ip.map(|ip| ("x-forwarded-for", ip)).into_iter().collect();
        self.post_json("/api/auth/login", &body, &headers).await
    }

    /// Creates the user, logs in, and returns the `session=<token>` cookie pair.
    pub async fn logged_in(&self, email: &str, password: &str) -> String {
        self.create_user(email, password).await;
        let res = self.login(email, password).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        res.session_cookie_pair()
    }

    /// Creates the user and returns a bearer token from `POST /api/auth/token`.
    pub async fn token(&self, email: &str, password: &str) -> String {
        self.create_user(email, password).await;
        let body = serde_json::json!({ "email": email, "password": password });
        let res = self.post_json("/api/auth/token", &body, &[]).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        res.json()["token"].as_str().unwrap().to_string()
    }

    /// A request with `Authorization: Bearer`; a body is sent as JSON.
    pub async fn bearer(
        &self,
        method: &str,
        uri: &str,
        token: &str,
        body: Option<serde_json::Value>,
    ) -> TestResponse {
        let req = Request::builder()
            .method(method)
            .uri(uri)
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        let req = match body {
            Some(b) => req
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(b.to_string())),
            None => req.body(Body::empty()),
        };
        self.request(req.unwrap()).await
    }

    pub async fn get_auth(&self, uri: &str, token: &str) -> TestResponse {
        self.bearer("GET", uri, token, None).await
    }

    pub async fn user_id(&self, token: &str) -> i64 {
        self.get_auth("/api/auth/me", token).await.json()["id"]
            .as_i64()
            .unwrap()
    }

    /// Starts the OAuth flow and runs the callback; returns the callback's `Location`.
    pub async fn callback_location(&self, token: &str, extra: &str) -> String {
        let res = self
            .bearer("POST", "/api/google/connect", token, None)
            .await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        let url = reqwest::Url::parse(res.json()["authorize_url"].as_str().unwrap()).unwrap();
        let state = url.query_pairs().find(|(k, _)| k == "state").unwrap().1;
        let res = self
            .get(&format!("/api/google/callback?state={state}{extra}"))
            .await;
        assert_eq!(res.status, StatusCode::FOUND, "{}", res.body);
        res.headers[header::LOCATION].to_str().unwrap().to_string()
    }

    /// The ticket from a `basal://oauth?status=pending&ticket=...` location.
    pub fn ticket(location: &str) -> String {
        location
            .strip_prefix("basal://oauth?status=pending&ticket=")
            .unwrap_or_else(|| panic!("not a pending redirect: {location}"))
            .to_string()
    }

    pub async fn complete(&self, token: &str, ticket: &str) -> TestResponse {
        self.bearer(
            "POST",
            "/api/google/complete",
            token,
            Some(serde_json::json!({ "ticket": ticket })),
        )
        .await
    }

    /// Connect, callback and complete, without waiting for the backfill.
    pub async fn link(&self, token: &str) {
        let loc = self.callback_location(token, "&code=c0de").await;
        let res = self.complete(token, &Self::ticket(&loc)).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        assert_eq!(res.json()["status"], "connected");
    }

    /// Links `token`'s user through the full flow and waits for the backfill to end.
    pub async fn connect(&self, token: &str) {
        self.link(token).await;
        self.wait_idle(self.user_id(token).await).await;
    }

    /// Row count of `table` for `user`.
    pub async fn rows(&self, table: &'static str, user: i64) -> i64 {
        db::with_conn(&self.state.db, move |c| {
            c.query_row(
                &format!("SELECT COUNT(*) FROM {table} WHERE user_id = ?1"),
                [user],
                |r| r.get(0),
            )
        })
        .await
        .unwrap()
    }

    pub fn stub(&self) -> &StubHealthApi {
        self.stub.as_deref().expect("test_app_google")
    }

    pub fn engine(&self) -> &Arc<Engine> {
        self.state.google.as_ref().expect("google configured")
    }

    /// Waits until no sync is running for `user`.
    pub async fn wait_idle(&self, user: i64) {
        for _ in 0..2000 {
            if !self.engine().is_syncing(user) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        panic!("sync did not finish");
    }

    pub async fn request(&self, req: Request<Body>) -> TestResponse {
        let res = self.router.clone().oneshot(req).await.unwrap();
        let (parts, body) = res.into_parts();
        let bytes = body.collect().await.unwrap().to_bytes();
        TestResponse {
            status: parts.status,
            headers: parts.headers,
            body: String::from_utf8_lossy(&bytes).into_owned(),
        }
    }
}
