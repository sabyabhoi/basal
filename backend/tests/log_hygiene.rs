//! Request logs must not contain session tokens, passwords, or OAuth codes, states and tickets.
//!
//! `TraceLayer::new_for_http()` must stay free of `include_headers(true)`: that would put the
//! `Cookie` and `Set-Cookie` headers, i.e. live session tokens, into the logs.
//!
//! This is its own test binary, with a single test, on purpose. `tracing` caches whether a
//! callsite is enabled, and when only a thread-local subscriber exists, another test thread
//! hitting the callsite first can disable it for good. Alone in its process, nothing races.

use std::sync::{Arc, Mutex};

use axum::{
    body::Body,
    http::{Request, header},
};
use backend::{app::build_app, config::Config, db, state::AppState, users};
use tower::ServiceExt;

#[derive(Clone, Default)]
struct Capture(Arc<Mutex<Vec<u8>>>);

impl std::io::Write for Capture {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

const PASSWORD: &str = "correct horse battery";

#[tokio::test]
async fn request_logs_never_contain_secrets() {
    let tmp = tempfile::tempdir().unwrap();
    let vars: Vec<(&str, String)> = vec![
        (
            "DATABASE_PATH",
            tmp.path().join("t.db").to_str().unwrap().into(),
        ),
        // Google configured (never called: the state and ticket below are unknown).
        ("GOOGLE_CLIENT_ID", "cid".into()),
        ("GOOGLE_CLIENT_SECRET", "csecret".into()),
        ("PUBLIC_URL", "https://basal.test".into()),
        (
            "TOKEN_ENCRYPTION_KEY",
            "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=".into(),
        ),
    ];
    let config =
        Config::from_lookup(|key| vars.iter().find(|(k, _)| *k == key).map(|(_, v)| v.clone()))
            .unwrap();
    let pool = db::open(&config.database_path).await.unwrap();
    users::create(&pool, "me@example.com", PASSWORD)
        .await
        .unwrap();
    let app = build_app(AppState::new(pool, config));

    let capture = Capture::default();
    let writer = capture.clone();
    let _guard = tracing::subscriber::set_default(
        tracing_subscriber::fmt()
            .with_max_level(tracing::Level::TRACE)
            .with_ansi(false)
            .with_writer(move || writer.clone())
            .finish(),
    );

    let login = app
        .clone()
        .oneshot(
            Request::post("/api/auth/login")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    serde_json::json!({ "email": "me@example.com", "password": PASSWORD })
                        .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(login.status(), 200);
    let set_cookie = login.headers()[header::SET_COOKIE].to_str().unwrap();
    let cookie = set_cookie.split(';').next().unwrap().to_string();
    let token = cookie.strip_prefix("session=").unwrap().to_string();

    let me = app
        .clone()
        .oneshot(
            Request::get("/api/auth/me")
                .header(header::COOKIE, &cookie)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(me.status(), 200);

    let callback = app
        .clone()
        .oneshot(
            Request::get("/api/google/callback?state=SECRETSTATE&code=SECRETCODE&scope=x")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(callback.status(), 302);
    let complete = app
        .clone()
        .oneshot(
            Request::post("/api/google/complete")
                .header(header::COOKIE, &cookie)
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"ticket":"SECRETTICKET"}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(complete.status(), 404);

    let logs = String::from_utf8(capture.0.lock().unwrap().clone()).unwrap();
    assert!(logs.contains("/api/google/callback"), "{logs}");
    assert!(!logs.contains("SECRET"), "{logs}");
    // Without this the assertions below would pass on an empty capture.
    assert!(logs.contains("finished processing request"), "{logs}");
    assert!(logs.contains("/api/auth/login"), "{logs}");
    assert!(!logs.contains(&token), "{logs}");
    assert!(!logs.to_lowercase().contains("cookie"), "{logs}");
    assert!(!logs.contains(PASSWORD), "{logs}");
}
