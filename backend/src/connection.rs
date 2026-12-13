//! Linking Google Health: OAuth connect/callback, disconnect, connection status, sync now.
//! Flow and rules: `docs/architecture.md` §Google OAuth flow.

use std::{collections::HashMap, sync::Arc};

use axum::{
    Json,
    extract::{Query, State},
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde::Serialize;
use serde_json::json;

use crate::{
    auth::AuthUser,
    civil, crypto, db,
    error::AppError,
    session::{self, TokenHash, unix_now},
    state::AppState,
    sync::{
        Engine,
        google::{self, GoogleError, Scope},
        store::{self, NewConnection},
    },
};

const STATE_TTL_SECS: i64 = 10 * 60;
const APP_REDIRECT: &str = "basal://oauth";

#[derive(Serialize)]
pub struct ConnectionView {
    pub status: &'static str,
    pub connected_at: Option<String>,
    pub last_sync_at: Option<String>,
    pub last_sync_error: Option<String>,
    pub syncing: bool,
    pub backfill_complete: bool,
    pub missing_scopes: Vec<&'static str>,
    pub refresh_token_expires_at: Option<String>,
}

fn engine(state: &AppState) -> Result<&Arc<Engine>, AppError> {
    state.google.as_ref().ok_or(AppError::GoogleNotConfigured)
}

pub async fn get_connection(
    user: AuthUser,
    State(state): State<AppState>,
) -> Result<Json<ConnectionView>, AppError> {
    let row = db::with_conn(&state.db, move |c| store::load_connection(c, user.id)).await?;
    let syncing = state.google.as_ref().is_some_and(|e| e.is_syncing(user.id));
    let view = match (&state.google, row) {
        (None, row) => ConnectionView {
            status: "not_configured",
            connected_at: None,
            last_sync_at: row.and_then(|r| r.last_sync_at).map(civil::rfc3339_utc),
            last_sync_error: None,
            syncing: false,
            backfill_complete: false,
            missing_scopes: vec![],
            refresh_token_expires_at: None,
        },
        (Some(_), None) => ConnectionView {
            status: "disconnected",
            connected_at: None,
            last_sync_at: None,
            last_sync_error: None,
            syncing,
            backfill_complete: false,
            missing_scopes: vec![],
            refresh_token_expires_at: None,
        },
        (Some(_), Some(r)) => ConnectionView {
            status: match r.status.as_str() {
                store::NEEDS_REAUTH => "needs_reauth",
                store::ACCOUNT_NOT_LINKED => "account_not_linked",
                _ => "connected",
            },
            connected_at: Some(civil::rfc3339_utc(r.connected_at)),
            last_sync_at: r.last_sync_at.map(civil::rfc3339_utc),
            last_sync_error: r.last_sync_error,
            syncing,
            backfill_complete: r.backfill_complete,
            missing_scopes: Scope::ALL
                .into_iter()
                .filter(|s| !r.granted.contains(s))
                .map(Scope::key)
                .collect(),
            refresh_token_expires_at: r.refresh_expires_at.map(civil::rfc3339_utc),
        },
    };
    Ok(Json(view))
}

pub async fn connect(
    user: AuthUser,
    State(state): State<AppState>,
) -> Result<Json<serde_json::Value>, AppError> {
    let engine = engine(&state)?;
    // Same format as a session token: 32 random bytes, base64url; only the SHA-256 is stored.
    let token = session::generate_token()
        .map_err(|e| AppError::Internal(format!("generating oauth state: {e}")))?;
    let (hash, expires) = (token.hash, unix_now() + STATE_TTL_SECS);
    db::with_conn(&state.db, move |c| {
        c.execute(
            "INSERT INTO oauth_states (state_hash, user_id, expires_at) VALUES (?1, ?2, ?3)",
            rusqlite::params![&hash[..], user.id, expires],
        )
    })
    .await?;
    Ok(Json(
        json!({ "authorize_url": google::authorize_url(&engine.cfg, &token.value) }),
    ))
}

/// Deletes the state (single use) and returns its user if it was live.
fn consume_state(
    c: &rusqlite::Connection,
    hash: &TokenHash,
    now: i64,
) -> rusqlite::Result<Option<i64>> {
    use rusqlite::OptionalExtension;
    let row: Option<(i64, i64)> = c
        .query_row(
            "DELETE FROM oauth_states WHERE state_hash = ?1 RETURNING user_id, expires_at",
            [&hash[..]],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    Ok(row.filter(|(_, exp)| *exp > now).map(|(u, _)| u))
}

pub fn purge_expired_states(c: &rusqlite::Connection, now: i64) -> rusqlite::Result<usize> {
    c.execute("DELETE FROM oauth_states WHERE expires_at <= ?1", [now])
}

/// 302 to the app with a tiny HTML body for browsers that cannot follow `basal://`.
fn back_to_app(result: Result<(), &'static str>) -> Response {
    let location = match result {
        Ok(()) => format!("{APP_REDIRECT}?status=connected"),
        Err(reason) => format!("{APP_REDIRECT}?status=error&reason={reason}"),
    };
    let body = format!(
        "<!doctype html><meta charset=\"utf-8\"><title>Basal</title>\
         <p>Return to the Basal app.</p><p><a href=\"{location}\">Open Basal</a></p>"
    );
    let mut res = (StatusCode::FOUND, body).into_response();
    let headers = res.headers_mut();
    headers.insert(
        header::LOCATION,
        HeaderValue::from_str(&location).expect("ascii"),
    );
    headers.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    res
}

pub async fn callback(
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<Response, AppError> {
    let engine = engine(&state)?.clone();
    let Some(hash) = q.get("state").and_then(|s| session::hash_cookie_value(s)) else {
        return Ok(back_to_app(Err("invalid_state")));
    };
    let now = unix_now();
    let Some(user) = db::with_conn(&state.db, move |c| consume_state(c, &hash, now)).await? else {
        return Ok(back_to_app(Err("invalid_state")));
    };
    if q.contains_key("error") {
        return Ok(back_to_app(Err("denied")));
    }
    let Some(code) = q.get("code").filter(|c| !c.is_empty()) else {
        return Ok(back_to_app(Err("exchange_failed")));
    };
    Ok(back_to_app(
        finish_link(&state, &engine, user, code, now).await?,
    ))
}

/// Exchanges the code, checks the Google Health profile and stores the link.
async fn finish_link(
    state: &AppState,
    engine: &Arc<Engine>,
    user: i64,
    code: &str,
    now: i64,
) -> Result<Result<(), &'static str>, AppError> {
    let grant = match engine.api.exchange_code(code).await {
        Ok(g) => g,
        Err(e) => {
            tracing::warn!(user, error = %e, "google code exchange failed");
            return Ok(Err("exchange_failed"));
        }
    };
    let Some(refresh) = grant.refresh_token.clone() else {
        tracing::warn!(user, "google returned no refresh token");
        return Ok(Err("exchange_failed"));
    };
    let granted = Scope::parse_granted(&grant.scope);
    if granted.is_empty() {
        if let Err(e) = engine.api.revoke(&refresh).await {
            tracing::warn!(user, error = %e, "revoking an unusable grant failed");
        }
        return Ok(Err("missing_scopes"));
    }
    let (health_user_id, status, result) = match engine.api.identity(&grant.access_token).await {
        Ok(id) => (Some(id.health_user_id), store::CONNECTED, Ok(())),
        Err(GoogleError::AccountNotLinked) => {
            (None, store::ACCOUNT_NOT_LINKED, Err("account_not_linked"))
        }
        Err(e) => {
            tracing::warn!(user, error = %e, "google identity check failed");
            return Ok(Err("exchange_failed"));
        }
    };
    let key = &engine.cfg.token_key;
    let encrypt =
        |s: &str| crypto::encrypt(key, s.as_bytes()).map_err(|e| AppError::Internal(e.to_string()));
    let conn = NewConnection {
        health_user_id,
        refresh_token_enc: encrypt(&refresh)?,
        access_token_enc: encrypt(&grant.access_token)?,
        access_expires_at: now + grant.expires_in,
        refresh_expires_at: grant.refresh_token_expires_in.map(|s| now + s),
        granted,
        status,
        now,
    };
    db::with_conn(&state.db, move |c| store::save_connection(c, user, &conn)).await?;
    if result.is_ok() {
        engine.trigger(user);
    }
    Ok(result)
}

pub async fn disconnect(
    user: AuthUser,
    State(state): State<AppState>,
    Query(q): Query<HashMap<String, String>>,
) -> Result<StatusCode, AppError> {
    let delete_data = match q.get("delete_data").map(String::as_str) {
        None | Some("false") => false,
        Some("true") => true,
        Some(_) => {
            return Err(AppError::BadRequest(
                "delete_data must be true or false".into(),
            ));
        }
    };
    let row = db::with_conn(&state.db, move |c| store::load_connection(c, user.id)).await?;
    if let (Some(engine), Some(row)) = (&state.google, row)
        && let Ok(refresh) = crypto::decrypt_string(&engine.cfg.token_key, &row.refresh_token_enc)
        && let Err(e) = engine.api.revoke(&refresh).await
    {
        tracing::warn!(user = user.id, error = %e, "revoking the google token failed");
    }
    db::with_conn(&state.db, move |c| {
        store::delete_connection(c, user.id, delete_data)
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn sync_now(
    user: AuthUser,
    State(state): State<AppState>,
) -> Result<(StatusCode, Json<serde_json::Value>), AppError> {
    let not_connected = || AppError::BadRequest("fitbit is not connected".into());
    let engine = state.google.as_ref().ok_or_else(not_connected)?;
    let row = db::with_conn(&state.db, move |c| store::load_connection(c, user.id)).await?;
    if !row.is_some_and(|r| r.status == store::CONNECTED) {
        return Err(not_connected());
    }
    let status = if engine.trigger(user.id) {
        "started"
    } else {
        "already_running"
    };
    Ok((StatusCode::ACCEPTED, Json(json!({ "status": status }))))
}

#[cfg(test)]
mod tests {
    use axum::http::{StatusCode, header};
    use reqwest::Url;
    use serde_json::json;

    use super::*;
    use crate::{
        sync::stub::{self, StubHealthApi},
        test_util::{TestApp, test_app, test_app_google},
    };

    const PW: &str = "correct horse battery";

    async fn count(app: &TestApp, sql: &'static str, user: i64) -> i64 {
        db::with_conn(&app.state.db, move |c| {
            c.query_row(sql, [user], |r| r.get(0))
        })
        .await
        .unwrap()
    }

    async fn user_id(app: &TestApp, token: &str) -> i64 {
        app.get_auth("/api/auth/me", token).await.json()["id"]
            .as_i64()
            .unwrap()
    }

    /// `POST /api/google/connect` and the `state` from its authorize URL.
    async fn start(app: &TestApp, token: &str) -> String {
        let res = app.bearer("POST", "/api/google/connect", token, None).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        let url = Url::parse(res.json()["authorize_url"].as_str().unwrap()).unwrap();
        url.query_pairs()
            .find(|(k, _)| k == "state")
            .unwrap()
            .1
            .into_owned()
    }

    async fn callback(app: &TestApp, query: &str) -> (String, crate::test_util::TestResponse) {
        let res = app.get(&format!("/api/google/callback?{query}")).await;
        assert_eq!(res.status, StatusCode::FOUND, "{}", res.body);
        let loc = res.headers[header::LOCATION].to_str().unwrap().to_string();
        (loc, res)
    }

    async fn connection(app: &TestApp, token: &str) -> serde_json::Value {
        let res = app.get_auth("/api/connection", token).await;
        assert_eq!(res.status, StatusCode::OK);
        res.json()
    }

    fn sample_app_stub() -> StubHealthApi {
        let stub = StubHealthApi::default();
        let today = civil::utc_today(unix_now());
        *stub.data.lock().unwrap() = stub::sample(today, 40);
        stub
    }

    #[tokio::test]
    async fn not_configured() {
        let app = test_app().await;
        let token = app.token("a@example.com", PW).await;
        let c = connection(&app, &token).await;
        assert_eq!(
            c,
            json!({
                "status": "not_configured", "connected_at": null, "last_sync_at": null,
                "last_sync_error": null, "syncing": false, "backfill_complete": false,
                "missing_scopes": [], "refresh_token_expires_at": null
            })
        );
        let res = app
            .bearer("POST", "/api/google/connect", &token, None)
            .await;
        assert_eq!(res.status, StatusCode::SERVICE_UNAVAILABLE);
        assert_eq!(
            res.json(),
            json!({ "error": "google health is not configured" })
        );
        let res = app.get("/api/google/callback?state=x&code=y").await;
        assert_eq!(res.status, StatusCode::SERVICE_UNAVAILABLE);
        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(res.status, StatusCode::BAD_REQUEST);
        assert_eq!(res.json(), json!({ "error": "fitbit is not connected" }));
        let res = app
            .bearer("DELETE", "/api/google/connection", &token, None)
            .await;
        assert_eq!(res.status, StatusCode::NO_CONTENT);
    }

    #[tokio::test]
    async fn connect_requires_auth() {
        let app = test_app_google(StubHealthApi::default()).await;
        let res = app
            .request(
                axum::http::Request::post("/api/google/connect")
                    .body(axum::body::Body::empty())
                    .unwrap(),
            )
            .await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn connect_flow_success() {
        let app = test_app_google(sample_app_stub()).await;
        let token = app.token("a@example.com", PW).await;
        let user = user_id(&app, &token).await;
        assert_eq!(connection(&app, &token).await["status"], "disconnected");

        let state = start(&app, &token).await;
        assert_eq!(state.len(), 43);
        // Only the hash is stored.
        let stored: Vec<u8> = db::with_conn(&app.state.db, |c| {
            c.query_row("SELECT state_hash FROM oauth_states", [], |r| r.get(0))
        })
        .await
        .unwrap();
        assert_eq!(stored, session::hash_cookie_value(&state).unwrap().to_vec());

        let (loc, res) = callback(&app, &format!("state={state}&code=c0de&scope=x")).await;
        assert_eq!(loc, "basal://oauth?status=connected");
        assert!(
            res.headers[header::CONTENT_TYPE]
                .to_str()
                .unwrap()
                .starts_with("text/html")
        );
        assert!(res.body.contains("Return to the Basal app"));
        app.wait_idle(user).await;

        let c = connection(&app, &token).await;
        assert_eq!(c["status"], "connected");
        assert_eq!(c["syncing"], false);
        assert_eq!(c["backfill_complete"], true);
        assert_eq!(c["missing_scopes"], json!([]));
        assert_eq!(c["last_sync_error"], json!(null));
        assert!(c["connected_at"].as_str().unwrap().ends_with('Z'));
        assert!(c["last_sync_at"].is_string());
        assert!(
            c["refresh_token_expires_at"].is_string(),
            "Testing-mode expiry is surfaced"
        );
        assert_eq!(
            count(
                &app,
                "SELECT COUNT(*) FROM oauth_states WHERE user_id = ?1",
                user
            )
            .await,
            0
        );

        // Tokens are encrypted at rest.
        let (r, a): (Vec<u8>, Vec<u8>) = db::with_conn(&app.state.db, |c| {
            c.query_row(
                "SELECT refresh_token_enc, access_token_enc FROM google_connections",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
        })
        .await
        .unwrap();
        for blob in [&r, &a] {
            assert!(!blob.windows(4).any(|w| w == b"stub"));
        }
        let key = app.engine().cfg.token_key;
        assert_eq!(crypto::decrypt_string(&key, &r).unwrap(), "stub-refresh");
        assert!(
            count(
                &app,
                "SELECT COUNT(*) FROM daily_metrics WHERE user_id = ?1",
                user
            )
            .await
                > 0
        );
    }

    #[tokio::test]
    async fn bad_states_are_rejected() {
        let app = test_app_google(StubHealthApi::default()).await;
        let token = app.token("a@example.com", PW).await;
        let user = user_id(&app, &token).await;

        for q in [
            "code=x",
            "state=garbage&code=x",
            &format!("state={}&code=x", "A".repeat(43)),
        ] {
            let (loc, _) = callback(&app, q).await;
            assert_eq!(
                loc, "basal://oauth?status=error&reason=invalid_state",
                "{q}"
            );
        }

        // Reused.
        let state = start(&app, &token).await;
        callback(&app, &format!("state={state}&code=x")).await;
        app.wait_idle(user).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(loc, "basal://oauth?status=error&reason=invalid_state");

        // Expired.
        let state = start(&app, &token).await;
        db::with_conn(&app.state.db, |c| {
            c.execute("UPDATE oauth_states SET expires_at = 0", [])
        })
        .await
        .unwrap();
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(loc, "basal://oauth?status=error&reason=invalid_state");
        assert_eq!(
            app.stub().calls("exchange"),
            1,
            "only the first callback exchanged"
        );
    }

    #[tokio::test]
    async fn expired_states_are_purged() {
        let app = test_app_google(StubHealthApi::default()).await;
        let token = app.token("a@example.com", PW).await;
        start(&app, &token).await;
        let n = db::with_conn(&app.state.db, |c| {
            purge_expired_states(c, unix_now() + STATE_TTL_SECS)
        })
        .await
        .unwrap();
        assert_eq!(n, 1);
    }

    #[tokio::test]
    async fn callback_failures() {
        let stub = StubHealthApi::default();
        stub.fail("exchange", GoogleError::InvalidGrant);
        stub.fail("identity", GoogleError::AccountNotLinked);
        stub.fail("identity", GoogleError::Unavailable);
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let reason = |loc: String| loc.rsplit_once("reason=").map(|(_, r)| r.to_string());

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&error=access_denied")).await;
        assert_eq!(reason(loc).as_deref(), Some("denied"));
        assert_eq!(app.stub().calls("exchange"), 0);

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}")).await;
        assert_eq!(reason(loc).as_deref(), Some("exchange_failed"), "no code");

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(reason(loc).as_deref(), Some("exchange_failed"));
        assert_eq!(connection(&app, &token).await["status"], "disconnected");

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(reason(loc).as_deref(), Some("account_not_linked"));
        assert_eq!(
            connection(&app, &token).await["status"],
            "account_not_linked"
        );
        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(res.status, StatusCode::BAD_REQUEST);

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(
            reason(loc).as_deref(),
            Some("exchange_failed"),
            "identity unavailable"
        );
    }

    #[tokio::test]
    async fn missing_scopes() {
        let stub = StubHealthApi::default();
        *stub.scope.lock().unwrap() = "openid email".into();
        let app = test_app_google(stub).await;
        let token = app.token("a@example.com", PW).await;
        let user = user_id(&app, &token).await;

        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(loc, "basal://oauth?status=error&reason=missing_scopes");
        assert_eq!(
            app.stub().calls("revoke"),
            1,
            "the useless grant is revoked"
        );
        assert_eq!(connection(&app, &token).await["status"], "disconnected");

        // Only sleep granted: connected, the other two reported, their data types skipped.
        *app.stub().scope.lock().unwrap() = Scope::Sleep.url().into();
        let state = start(&app, &token).await;
        let (loc, _) = callback(&app, &format!("state={state}&code=x")).await;
        assert_eq!(loc, "basal://oauth?status=connected");
        app.wait_idle(user).await;
        let c = connection(&app, &token).await;
        assert_eq!(c["status"], "connected");
        assert_eq!(c["missing_scopes"], json!(["activity", "health_metrics"]));
        assert_eq!(app.stub().calls("sleep"), 1);
        assert_eq!(app.stub().calls("daily") + app.stub().calls("steps"), 0);
    }

    #[tokio::test]
    async fn disconnect_keeps_or_deletes_data() {
        let app = test_app_google(sample_app_stub()).await;
        let token = app.token("a@example.com", PW).await;
        let user = user_id(&app, &token).await;
        let rows = |app: &TestApp| {
            let app_db = app.state.db.clone();
            async move {
                db::with_conn(&app_db, move |c| {
                    c.query_row(
                        "SELECT (SELECT COUNT(*) FROM daily_metrics WHERE user_id = ?1)
                              + (SELECT COUNT(*) FROM sleep_sessions WHERE user_id = ?1)
                              + (SELECT COUNT(*) FROM hourly_steps WHERE user_id = ?1)
                              + (SELECT COUNT(*) FROM heart_rate_5min WHERE user_id = ?1)
                              + (SELECT COUNT(*) FROM sleep_segments WHERE user_id = ?1)",
                        [user],
                        |r| r.get::<_, i64>(0),
                    )
                })
                .await
                .unwrap()
            }
        };

        app.connect(&token).await;
        let before = rows(&app).await;
        assert!(before > 0);
        let res = app
            .bearer("DELETE", "/api/google/connection", &token, None)
            .await;
        assert_eq!(res.status, StatusCode::NO_CONTENT);
        assert_eq!(app.stub().calls("revoke"), 1);
        assert_eq!(connection(&app, &token).await["status"], "disconnected");
        assert_eq!(rows(&app).await, before, "data kept by default");
        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(
            res.status,
            StatusCode::BAD_REQUEST,
            "sync 400 when disconnected"
        );

        app.connect(&token).await;
        let res = app
            .bearer(
                "DELETE",
                "/api/google/connection?delete_data=true",
                &token,
                None,
            )
            .await;
        assert_eq!(res.status, StatusCode::NO_CONTENT);
        assert_eq!(rows(&app).await, 0);
        assert_eq!(connection(&app, &token).await["status"], "disconnected");

        let res = app
            .bearer(
                "DELETE",
                "/api/google/connection?delete_data=yes",
                &token,
                None,
            )
            .await;
        assert_eq!(res.status, StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn sync_endpoint_starts_or_reports_running() {
        let app = test_app_google(StubHealthApi::default()).await;
        let token = app.token("a@example.com", PW).await;
        let user = user_id(&app, &token).await;
        app.connect(&token).await;

        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(res.status, StatusCode::ACCEPTED);
        assert_eq!(res.json(), json!({ "status": "started" }));
        app.wait_idle(user).await;

        assert!(app.engine().trigger(user));
        let res = app.bearer("POST", "/api/sync", &token, None).await;
        assert_eq!(res.status, StatusCode::ACCEPTED);
        assert_eq!(res.json(), json!({ "status": "already_running" }));
        app.wait_idle(user).await;
    }
}
