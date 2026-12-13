//! Session auth: cookie login, bearer tokens (`POST /api/auth/token`), logout, `me`, and the
//! `AuthUser` extractor.
//!
//! There is no signup; accounts come from the `create-user` CLI command. Passwords are checked
//! with Argon2id (`password`), sessions live in SQLite (`session`), failed logins are rate
//! limited per IP (`rate_limit`), and `csrf::check` guards every mutation.

use std::sync::PoisonError;

use axum::{
    Json,
    extract::{FromRequestParts, State},
    http::{HeaderMap, HeaderValue, StatusCode, header, request::Parts},
    response::{IntoResponse, Response},
};
use serde::{Deserialize, Serialize};

use crate::{
    db,
    error::AppError,
    json::ApiJson,
    password::{self, DUMMY_HASH},
    rate_limit::{ClientIp, retry_after_secs},
    session::{self, TokenHash},
    state::AppState,
    users::{self, Credentials, User},
};

const COOKIE_NAME: &str = "session";
/// The cookie outlives any server-side session on purpose. The cookie is only sent at login,
/// but the session slides: `sessions.expires_at` is the one clock, and a cookie that expired
/// at 30 days would log out a user the server still considers active. 400 days is the longest
/// lifetime Chrome honours; the server deletes the session long before then if it goes idle.
const COOKIE_MAX_AGE_SECS: i64 = 400 * 24 * 60 * 60;

#[derive(Deserialize)]
pub struct LoginRequest {
    pub email: String,
    pub password: String,
}

/// The logged-in user. Take it as a handler argument to protect that route: without a valid,
/// unexpired session the request is answered 401 before the handler runs.
///
/// ```ignore
/// async fn list_tasks(user: AuthUser, State(state): State<AppState>) -> Result<Json<Vec<Task>>, AppError> {
///     // Scope every query by `user.id`.
/// }
/// ```
pub struct AuthUser {
    pub id: i64,
    pub email: String,
}

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &AppState,
    ) -> Result<Self, Self::Rejection> {
        let hash = token_hash(&parts.headers).ok_or(AppError::Unauthorized)?;
        let now = session::unix_now();
        db::with_conn(&state.db, move |c| session::lookup(c, &hash, now))
            .await?
            .map(|u| Self {
                id: u.id,
                email: u.email,
            })
            .ok_or(AppError::Unauthorized)
    }
}

pub async fn login(
    State(state): State<AppState>,
    ClientIp(ip): ClientIp,
    ApiJson(req): ApiJson<LoginRequest>,
) -> Result<Response, AppError> {
    let (user, token) = start_session(&state, ip, req).await?;
    Ok((
        StatusCode::OK,
        [(
            header::SET_COOKIE,
            cookie(&token, COOKIE_MAX_AGE_SECS, state.config.cookie_secure),
        )],
        Json(user),
    )
        .into_response())
}

#[derive(Serialize)]
pub struct TokenResponse {
    pub token: String,
    pub user: User,
}

/// Same as `login`, for clients that carry the session as `Authorization: Bearer`: the token
/// comes back in the body and no cookie is set.
pub async fn token(
    State(state): State<AppState>,
    ClientIp(ip): ClientIp,
    ApiJson(req): ApiJson<LoginRequest>,
) -> Result<Json<TokenResponse>, AppError> {
    let (user, token) = start_session(&state, ip, req).await?;
    Ok(Json(TokenResponse { token, user }))
}

/// Rate limit, password check and session creation shared by `login` and `token`.
/// Returns the user and the raw token.
async fn start_session(
    state: &AppState,
    ip: std::net::IpAddr,
    req: LoginRequest,
) -> Result<(User, String), AppError> {
    // Counted before the password is checked, so concurrent guesses cannot all pass a check
    // made earlier. A success clears it again.
    state
        .login_limiter
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .try_acquire(ip)
        .map_err(|wait| AppError::TooManyRequests {
            retry_after_secs: retry_after_secs(wait),
        })?;

    let user = authenticate(state, req)
        .await?
        .ok_or(AppError::InvalidCredentials)?;
    state
        .login_limiter
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clear(ip);

    let token = session::generate_token()
        .map_err(|e| AppError::Internal(format!("generating session token: {e}")))?;
    let now = session::unix_now();
    let (user_id, hash) = (user.id, token.hash);
    db::with_conn(&state.db, move |c| {
        session::purge_expired(c, now)?;
        session::create(c, user_id, &hash, now)
    })
    .await?;

    Ok((
        User {
            id: user.id,
            email: user.email,
        },
        token.value,
    ))
}

/// `Some` only for the right password. A wrong password, an unknown email and a password too
/// long to be real all end the same way, and the unknown-email path still pays for a hash so
/// the response time does not reveal which emails exist.
async fn authenticate(
    state: &AppState,
    req: LoginRequest,
) -> Result<Option<Credentials>, AppError> {
    if password::exceeds_max(&req.password) {
        return Ok(None);
    }
    let found = match users::normalize_email(&req.email) {
        Ok(email) => db::with_conn(&state.db, move |c| users::find_credentials(c, &email)).await?,
        Err(_) => None,
    };
    let stored = found.as_ref().map_or(DUMMY_HASH, |u| &u.password_hash);
    let matches = password::verify(req.password, stored.to_owned())
        .await
        .map_err(|e| AppError::Internal(e.to_string()))?;
    Ok(found.filter(|_| matches))
}

/// Deletes the server-side session, if there is one, and clears the cookie. Always 204.
pub async fn logout(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Response, AppError> {
    if let Some(hash) = token_hash(&headers) {
        db::with_conn(&state.db, move |c| session::delete(c, &hash)).await?;
    }
    Ok((
        StatusCode::NO_CONTENT,
        [(
            header::SET_COOKIE,
            cookie("", 0, state.config.cookie_secure),
        )],
    )
        .into_response())
}

pub async fn me(user: AuthUser) -> Json<User> {
    Json(User {
        id: user.id,
        email: user.email,
    })
}

/// The `Set-Cookie` value. `max_age` 0 with an empty value clears the cookie.
fn cookie(value: &str, max_age: i64, secure: bool) -> HeaderValue {
    let secure = if secure { "; Secure" } else { "" };
    HeaderValue::from_str(&format!(
        "{COOKIE_NAME}={value}; HttpOnly; SameSite=Lax; Path=/; Max-Age={max_age}{secure}"
    ))
    .expect("token and attributes are visible ASCII")
}

/// The token of an `Authorization: Bearer <token>` header, if the request has one.
pub fn bearer(headers: &HeaderMap) -> Option<&str> {
    let v = headers.get(header::AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = v.split_once(' ')?;
    scheme.eq_ignore_ascii_case("bearer").then(|| token.trim())
}

/// Hash of the request's session token. A bearer header wins and the cookie is then ignored
/// (a bad bearer token fails, it does not fall back). Otherwise the `Cookie` headers decide;
/// when the cookie appears more than once the first one decides, so a shadowed cookie fails
/// instead of being guessed at.
fn token_hash(headers: &HeaderMap) -> Option<TokenHash> {
    if let Some(t) = bearer(headers) {
        return session::hash_cookie_value(t);
    }
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .find_map(|pair| {
            let (name, value) = pair.split_once('=')?;
            (name.trim() == COOKIE_NAME).then(|| value.trim())
        })
        .and_then(session::hash_cookie_value)
}

#[cfg(test)]
mod tests {
    use std::{net::SocketAddr, time::Duration};

    use axum::{
        Router,
        body::Body,
        extract::ConnectInfo,
        http::{Request, StatusCode, header},
        routing::get,
    };
    use http_body_util::BodyExt;
    use rusqlite::Connection;
    use serde_json::json;
    use tower::ServiceExt;

    use super::*;
    use crate::test_util::{TestApp, TestResponse, test_app, test_app_with};

    const PW: &str = "correct horse battery";
    const EMAIL: &str = "me@example.com";

    /// Runs SQL against the test database.
    async fn sql<T: Send + 'static>(
        app: &TestApp,
        f: impl FnOnce(&mut Connection) -> rusqlite::Result<T> + Send + 'static,
    ) -> T {
        db::with_conn(&app.state.db, f).await.unwrap()
    }

    async fn session_rows(app: &TestApp) -> i64 {
        sql(app, |c| {
            c.query_row("SELECT COUNT(*) FROM sessions", [], |r| r.get(0))
        })
        .await
    }

    async fn session_times(app: &TestApp) -> (i64, i64) {
        sql(app, |c| {
            c.query_row("SELECT last_seen_at, expires_at FROM sessions", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
        })
        .await
    }

    fn unauthorized() -> serde_json::Value {
        json!({ "error": "unauthorized" })
    }

    // ---- login ----

    #[tokio::test]
    async fn login_sets_the_session_cookie_and_me_accepts_it() {
        let app = test_app().await;
        let user = app.create_user(EMAIL, PW).await;

        // Email is normalized on the way in.
        let res = app.login("  ME@Example.COM ", PW).await;
        assert_eq!(res.status, StatusCode::OK);
        assert_eq!(res.json(), json!({ "id": user.id, "email": EMAIL }));

        let set_cookie = res.session_set_cookie();
        let mut parts = set_cookie.split("; ");
        let (name, value) = parts.next().unwrap().split_once('=').unwrap();
        assert_eq!(name, "session");
        assert_eq!(value.len(), 43, "32 bytes, base64url, no padding");
        assert!(
            value
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
        );
        let mut attrs: Vec<&str> = parts.collect();
        attrs.sort_unstable();
        assert_eq!(
            attrs,
            [
                "HttpOnly",
                "Max-Age=34560000",
                "Path=/",
                "SameSite=Lax",
                "Secure"
            ]
        );

        let me = app
            .get_with_cookie("/api/auth/me", &res.session_cookie_pair())
            .await;
        assert_eq!(me.status, StatusCode::OK);
        assert_eq!(me.json(), json!({ "id": user.id, "email": EMAIL }));
    }

    #[tokio::test]
    async fn me_without_a_session_is_401() {
        let app = test_app().await;
        let res = app.get("/api/auth/me").await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        assert_eq!(res.json(), unauthorized());
    }

    #[tokio::test]
    async fn secure_flag_follows_config() {
        let app = test_app_with(|c| c.cookie_secure = false).await;
        app.create_user(EMAIL, PW).await;
        let login = app.login(EMAIL, PW).await;
        assert_eq!(login.status, StatusCode::OK);
        let set = login.session_set_cookie();
        assert!(!set.contains("Secure"), "{set}");
        assert!(
            set.contains("HttpOnly") && set.contains("SameSite=Lax"),
            "{set}"
        );

        let out = app
            .request(
                Request::post("/api/auth/logout")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await;
        assert!(!out.session_set_cookie().contains("Secure"));
    }

    #[tokio::test]
    async fn each_login_gets_its_own_session() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let a = app.login(EMAIL, PW).await.session_cookie_pair();
        let b = app.login(EMAIL, PW).await.session_cookie_pair();
        assert_ne!(a, b);
        assert_eq!(session_rows(&app).await, 2);
    }

    #[tokio::test]
    async fn wrong_password_and_unknown_email_are_indistinguishable() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;

        let wrong_password = app.login(EMAIL, "not the right password").await;
        let unknown_email = app
            .login("nobody@example.com", "not the right password")
            .await;
        let malformed_email = app.login("not an email", "not the right password").await;

        for res in [&wrong_password, &unknown_email, &malformed_email] {
            assert_eq!(res.status, StatusCode::UNAUTHORIZED);
            assert!(res.set_cookies().is_empty());
        }
        assert_eq!(
            wrong_password.body,
            r#"{"error":"invalid email or password"}"#
        );
        assert_eq!(wrong_password.body, unknown_email.body);
        assert_eq!(wrong_password.body, malformed_email.body);
        assert_eq!(wrong_password.headers, unknown_email.headers);
        assert_eq!(wrong_password.headers, malformed_email.headers);
        assert_eq!(session_rows(&app).await, 0);
    }

    #[tokio::test]
    async fn rate_limit_trips_on_the_sixth_failure_and_resets_after_the_window() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;

        for i in 1..=5 {
            let res = app.login(EMAIL, "not the right password").await;
            assert_eq!(res.status, StatusCode::UNAUTHORIZED, "attempt {i}");
        }
        let res = app.login(EMAIL, "not the right password").await;
        assert_eq!(res.status, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(
            res.json(),
            json!({ "error": "too many attempts, try again later" })
        );
        assert_eq!(res.headers[header::RETRY_AFTER], "900");

        // Locked out means locked out: even the right password is refused, and no session
        // is created.
        let res = app.login(EMAIL, PW).await;
        assert_eq!(res.status, StatusCode::TOO_MANY_REQUESTS);
        assert!(res.set_cookies().is_empty());
        assert_eq!(session_rows(&app).await, 0);

        // Retry-After counts down.
        app.clock.advance(Duration::from_secs(600));
        let res = app.login(EMAIL, PW).await;
        assert_eq!(res.status, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(res.headers[header::RETRY_AFTER], "300");

        app.clock.advance(Duration::from_secs(300));
        let res = app.login(EMAIL, PW).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
    }

    #[tokio::test]
    async fn successful_login_clears_the_failures() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        for _ in 0..4 {
            assert_eq!(app.login(EMAIL, "not the right password").await.status, 401);
        }
        assert_eq!(app.login(EMAIL, PW).await.status, 200);
        // Four more would be eight failures without the reset.
        for _ in 0..4 {
            assert_eq!(app.login(EMAIL, "not the right password").await.status, 401);
        }
        assert_eq!(app.login(EMAIL, PW).await.status, 200);
    }

    #[tokio::test]
    async fn unknown_emails_are_rate_limited_too() {
        let app = test_app().await;
        for _ in 0..5 {
            assert_eq!(app.login("nobody@example.com", PW).await.status, 401);
        }
        assert_eq!(app.login("nobody@example.com", PW).await.status, 429);
    }

    #[tokio::test]
    async fn rate_limit_is_per_client_ip() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let attacker = Some("203.0.113.1");
        for _ in 0..5 {
            assert_eq!(
                app.login_from(EMAIL, "nope nope nope nope", attacker)
                    .await
                    .status,
                401
            );
        }
        assert_eq!(app.login_from(EMAIL, PW, attacker).await.status, 429);
        // Another address, and the no-header fallback key, are unaffected.
        assert_eq!(
            app.login_from(EMAIL, PW, Some("203.0.113.2")).await.status,
            200
        );
        assert_eq!(app.login_from(EMAIL, PW, None).await.status, 200);
        // Entries left of the proxy-appended one are client-supplied and ignored: sending a
        // fresh fake address does not dodge the limit.
        assert_eq!(
            app.login_from(EMAIL, PW, Some("198.51.100.7, 203.0.113.1"))
                .await
                .status,
            429
        );
    }

    #[tokio::test]
    async fn rate_limit_treats_an_ipv6_64_and_mapped_ipv4_as_one_client() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;

        // Five failures from one address of a /64 ...
        for i in 1..=5 {
            let res = app
                .login_from(
                    EMAIL,
                    "nope nope nope nope",
                    Some(&format!("2001:db8:1:2::{i}")),
                )
                .await;
            assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        }
        // ... lock out every other address in it, but not a neighbouring /64.
        let same_64 = Some("2001:db8:1:2:ffff:ffff:ffff:ffff");
        assert_eq!(
            app.login_from(EMAIL, PW, same_64).await.status,
            StatusCode::TOO_MANY_REQUESTS
        );
        let other_64 = Some("2001:db8:1:3::1");
        assert_eq!(
            app.login_from(EMAIL, PW, other_64).await.status,
            StatusCode::OK
        );

        // IPv4 written as an IPv4-mapped IPv6 address is the same client as plain IPv4.
        for _ in 0..5 {
            let res = app
                .login_from(EMAIL, "nope nope nope nope", Some("203.0.113.50"))
                .await;
            assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        }
        let mapped = Some("::ffff:203.0.113.50");
        assert_eq!(
            app.login_from(EMAIL, PW, mapped).await.status,
            StatusCode::TOO_MANY_REQUESTS
        );
    }

    #[tokio::test]
    async fn without_forwarded_for_the_tcp_peer_is_the_key() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let login_from_peer = |peer: &'static str, password: &'static str| {
            let mut req = Request::post("/api/auth/login")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({ "email": EMAIL, "password": password }).to_string(),
                ))
                .unwrap();
            req.extensions_mut()
                .insert(ConnectInfo(peer.parse::<SocketAddr>().unwrap()));
            app.request(req)
        };
        for _ in 0..5 {
            assert_eq!(
                login_from_peer("192.0.2.1:1111", "nope nope nope nope")
                    .await
                    .status,
                401
            );
        }
        // Same IP, new source port: still the same key.
        assert_eq!(login_from_peer("192.0.2.1:2222", PW).await.status, 429);
        assert_eq!(login_from_peer("192.0.2.2:1111", PW).await.status, 200);
    }

    #[tokio::test]
    async fn overlong_password_is_rejected_before_hashing() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;

        // Plant a hash for a password no policy-conforming account can have. If login hashed
        // the 129-character attempt it would succeed; the 128-character control proves the
        // planted hash itself works.
        let (long, max) = ("x".repeat(129), "x".repeat(128));
        let (long_hash, max_hash) = (
            password::hash(long.clone()).await.unwrap(),
            password::hash(max.clone()).await.unwrap(),
        );

        sql(&app, move |c| {
            c.execute("UPDATE users SET password_hash = ?1", [long_hash])
        })
        .await;
        let res = app.login(EMAIL, &long).await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        assert_eq!(res.body, r#"{"error":"invalid email or password"}"#);

        sql(&app, move |c| {
            c.execute("UPDATE users SET password_hash = ?1", [max_hash])
        })
        .await;
        assert_eq!(app.login(EMAIL, &max).await.status, StatusCode::OK);
    }

    #[tokio::test]
    async fn malformed_login_bodies_are_400_and_not_counted() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let post = |body: &'static str| {
            app.request(
                Request::post("/api/auth/login")
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(body))
                    .unwrap(),
            )
        };
        for body in [
            "not json",
            "{}",
            r#"{"email":"a@b.c"}"#,
            r#"{"email":1,"password":2}"#,
            "",
        ] {
            let res = post(body).await;
            assert_eq!(res.status, StatusCode::BAD_REQUEST, "{body:?}");
            assert_eq!(
                res.json(),
                json!({ "error": "invalid request body" }),
                "{body:?}"
            );
        }
        assert_eq!(app.login(EMAIL, PW).await.status, StatusCode::OK);
    }

    #[tokio::test]
    async fn login_deletes_expired_sessions() {
        let app = test_app().await;
        let user = app.create_user(EMAIL, PW).await;
        sql(&app, move |c| {
            c.execute(
                "INSERT INTO sessions (token_hash, user_id, created_at, last_seen_at, expires_at)
                 VALUES (x'00', ?1, 0, 0, 1)",
                [user.id],
            )
        })
        .await;
        assert_eq!(session_rows(&app).await, 1);
        assert_eq!(app.login(EMAIL, PW).await.status, StatusCode::OK);
        assert_eq!(session_rows(&app).await, 1, "only the new session remains");
    }

    // ---- sessions ----

    #[tokio::test]
    async fn expired_session_is_401_and_its_row_is_deleted() {
        let app = test_app().await;
        let cookie = app.logged_in(EMAIL, PW).await;
        sql(&app, |c| {
            c.execute(
                "UPDATE sessions SET expires_at = ?1",
                [session::unix_now() - 1],
            )
        })
        .await;

        let res = app.get_with_cookie("/api/auth/me", &cookie).await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        assert_eq!(res.json(), unauthorized());
        assert_eq!(session_rows(&app).await, 0);
    }

    #[tokio::test]
    async fn sliding_refresh_only_when_last_seen_is_over_an_hour_old() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let login = app.login(EMAIL, PW).await;
        assert_eq!(login.status, StatusCode::OK);
        // The cookie is set once, at login, so its lifetime must exceed the 30-day session:
        // the server's `expires_at` is the only clock that ends a sliding session.
        let max_age: i64 = login
            .session_set_cookie()
            .split("; ")
            .find_map(|a| a.strip_prefix("Max-Age="))
            .unwrap()
            .parse()
            .unwrap();
        assert_eq!(max_age, 400 * 24 * 60 * 60);
        assert!(max_age > session::TTL_SECS);
        let cookie = login.session_cookie_pair();
        let me = || app.get_with_cookie("/api/auth/me", &cookie);

        // Seen a minute ago: the request must not write.
        let now = session::unix_now();
        sql(&app, move |c| {
            c.execute(
                "UPDATE sessions SET last_seen_at = ?1, expires_at = ?2",
                [now - 60, now + 1000],
            )
        })
        .await;
        assert_eq!(me().await.status, StatusCode::OK);
        assert_eq!(session_times(&app).await, (now - 60, now + 1000));

        // Idle for over an hour: last_seen_at and expires_at both move forward.
        sql(&app, move |c| {
            c.execute(
                "UPDATE sessions SET last_seen_at = ?1, expires_at = ?2",
                [now - 3601, now + 1000],
            )
        })
        .await;
        let before = session::unix_now();
        assert_eq!(me().await.status, StatusCode::OK);
        let (last_seen, expires) = session_times(&app).await;
        assert!(last_seen >= before, "{last_seen} < {before}");
        assert_eq!(expires, last_seen + session::TTL_SECS);

        // And right after, the next request leaves it alone again.
        assert_eq!(me().await.status, StatusCode::OK);
        assert_eq!(session_times(&app).await, (last_seen, expires));
    }

    #[tokio::test]
    async fn logout_deletes_the_session_clears_the_cookie_and_the_old_cookie_stops_working() {
        let app = test_app().await;
        let cookie = app.logged_in(EMAIL, PW).await;
        let other = app.login(EMAIL, PW).await.session_cookie_pair();
        assert_eq!(session_rows(&app).await, 2);

        let res = app
            .request(
                Request::post("/api/auth/logout")
                    .header(header::COOKIE, &cookie)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await;
        assert_eq!(res.status, StatusCode::NO_CONTENT);
        assert!(res.body.is_empty());
        let set = res.session_set_cookie();
        assert!(set.starts_with("session=;"), "{set}");
        assert!(set.contains("Max-Age=0"), "{set}");
        assert!(set.contains("Path=/") && set.contains("HttpOnly"), "{set}");

        assert_eq!(session_rows(&app).await, 1);
        let replay = app.get_with_cookie("/api/auth/me", &cookie).await;
        assert_eq!(replay.status, StatusCode::UNAUTHORIZED);
        assert_eq!(replay.json(), unauthorized());
        // Other devices stay logged in.
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &other).await.status,
            StatusCode::OK
        );
    }

    #[tokio::test]
    async fn logout_without_a_session_is_a_204() {
        let app = test_app().await;
        for cookie in [
            None,
            Some("session=garbage"),
            Some("session="),
            Some("other=1"),
        ] {
            let mut req = Request::post("/api/auth/logout");
            if let Some(cookie) = cookie {
                req = req.header(header::COOKIE, cookie);
            }
            let res = app.request(req.body(Body::empty()).unwrap()).await;
            assert_eq!(res.status, StatusCode::NO_CONTENT, "{cookie:?}");
            assert!(res.session_set_cookie().contains("Max-Age=0"));
        }
        // Twice in a row with a real cookie.
        let cookie = app.logged_in(EMAIL, PW).await;
        for _ in 0..2 {
            let req = Request::post("/api/auth/logout")
                .header(header::COOKIE, &cookie)
                .body(Body::empty())
                .unwrap();
            assert_eq!(app.request(req).await.status, StatusCode::NO_CONTENT);
        }
    }

    #[tokio::test]
    async fn tampered_or_garbage_cookies_are_401() {
        let app = test_app().await;
        let cookie = app.logged_in(EMAIL, PW).await;
        let token = cookie.strip_prefix("session=").unwrap();
        let flip = |i: usize| {
            let mut bytes = token.as_bytes().to_vec();
            bytes[i] = if bytes[i] == b'A' { b'B' } else { b'A' };
            format!("session={}", String::from_utf8(bytes).unwrap())
        };
        let bad = [
            flip(0),
            flip(20),
            flip(42),
            format!("session={token}x"),
            format!("session={}", &token[1..]),
            "session=garbage".to_string(),
            "session=".to_string(),
            format!("Session={token}"),
            format!("xsession={token}"),
            // The first `session` cookie decides: a shadowing bad one is not skipped.
            format!("session=garbage; {cookie}"),
        ];
        for cookie in bad {
            let res = app.get_with_cookie("/api/auth/me", &cookie).await;
            assert_eq!(res.status, StatusCode::UNAUTHORIZED, "{cookie}");
            assert_eq!(res.json(), unauthorized(), "{cookie}");
        }
        // Sanity: the untouched cookie, alone and among others, still works.
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            StatusCode::OK
        );
        let among = format!("a=b; {cookie} ; c=d");
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &among).await.status,
            StatusCode::OK
        );
    }

    #[tokio::test]
    async fn set_password_invalidates_every_session() {
        let app = test_app().await;
        let first = app.logged_in(EMAIL, PW).await;
        let second = app.login(EMAIL, PW).await.session_cookie_pair();
        for c in [&first, &second] {
            assert_eq!(
                app.get_with_cookie("/api/auth/me", c).await.status,
                StatusCode::OK
            );
        }

        users::set_password(&app.state.db, EMAIL, "a brand new password")
            .await
            .unwrap();

        for c in [&first, &second] {
            let res = app.get_with_cookie("/api/auth/me", c).await;
            assert_eq!(res.status, StatusCode::UNAUTHORIZED);
        }
        assert_eq!(app.login(EMAIL, PW).await.status, StatusCode::UNAUTHORIZED);
        assert_eq!(
            app.login(EMAIL, "a brand new password").await.status,
            StatusCode::OK
        );
    }

    // ---- AuthUser ----

    #[tokio::test]
    async fn auth_user_guards_a_route() {
        let app = test_app().await;
        let router = Router::new()
            .route(
                "/protected",
                get(|user: AuthUser| async move { format!("{} {}", user.id, user.email) }),
            )
            .with_state(app.state.clone());
        let send = |cookie: Option<String>| {
            let router = router.clone();
            async move {
                let mut req = Request::get("/protected");
                if let Some(cookie) = cookie {
                    req = req.header(header::COOKIE, cookie);
                }
                let res = router
                    .oneshot(req.body(Body::empty()).unwrap())
                    .await
                    .unwrap();
                let status = res.status();
                let body = res.into_body().collect().await.unwrap().to_bytes();
                (status, String::from_utf8(body.to_vec()).unwrap())
            }
        };

        let (status, body) = send(None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&body).unwrap(),
            unauthorized()
        );
        assert_eq!(
            send(Some("session=garbage".into())).await.0,
            StatusCode::UNAUTHORIZED
        );

        let cookie = app.logged_in(EMAIL, PW).await;
        let (status, body) = send(Some(cookie.clone())).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(body, format!("1 {EMAIL}"));

        // Once the session expires the same cookie is refused.
        sql(&app, |c| {
            c.execute("UPDATE sessions SET expires_at = 0", [])
        })
        .await;
        assert_eq!(send(Some(cookie)).await.0, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn healthz_stays_public() {
        let app = test_app().await;
        assert_eq!(app.get("/api/healthz").await.status, StatusCode::OK);
    }

    // ---- CSRF, through the real router ----

    #[tokio::test]
    async fn csrf_rules_apply_to_login_and_logout() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let creds = json!({ "email": EMAIL, "password": PW });
        let host = ("host", "app.example.com");

        // Mismatched Origin: forbidden, even with the right password, and nothing is created.
        let res = app
            .post_json(
                "/api/auth/login",
                &creds,
                &[host, ("origin", "https://evil.example.org")],
            )
            .await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(res.json(), json!({ "error": "forbidden" }));
        assert!(res.set_cookies().is_empty());
        assert_eq!(session_rows(&app).await, 0);

        // Matching Origin: fine.
        let res = app
            .post_json(
                "/api/auth/login",
                &creds,
                &[host, ("origin", "https://app.example.com")],
            )
            .await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        let cookie = res.session_cookie_pair();

        // No Origin, cross-site fetch metadata: forbidden. Same-origin: fine.
        let res = app
            .post_json(
                "/api/auth/login",
                &creds,
                &[host, ("sec-fetch-site", "cross-site")],
            )
            .await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        let res = app
            .post_json(
                "/api/auth/login",
                &creds,
                &[host, ("sec-fetch-site", "same-origin")],
            )
            .await;
        assert_eq!(res.status, StatusCode::OK);

        // Wrong content type: 415, before the body is looked at.
        let res = app
            .request(
                Request::post("/api/auth/login")
                    .header(header::CONTENT_TYPE, "text/plain")
                    .body(Body::from(creds.to_string()))
                    .unwrap(),
            )
            .await;
        assert_eq!(res.status, StatusCode::UNSUPPORTED_MEDIA_TYPE);
        assert_eq!(
            res.json(),
            json!({ "error": "content-type must be application/json" })
        );

        // Logout is a mutation too: a cross-origin logout is refused and the session survives.
        let logout = |headers: &[(&str, &str)]| {
            let mut req = Request::post("/api/auth/logout").header(header::COOKIE, &cookie);
            for (k, v) in headers {
                req = req.header(*k, *v);
            }
            app.request(req.body(Body::empty()).unwrap())
        };
        let res = logout(&[host, ("origin", "https://evil.example.org")]).await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            StatusCode::OK
        );
        // An empty body needs no content type.
        assert_eq!(
            logout(&[host, ("origin", "https://app.example.com")])
                .await
                .status,
            StatusCode::NO_CONTENT
        );
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            StatusCode::UNAUTHORIZED
        );
    }

    #[tokio::test]
    async fn get_requests_ignore_csrf_headers() {
        let app = test_app().await;
        let cookie = app.logged_in(EMAIL, PW).await;
        for path in ["/api/auth/me", "/api/healthz"] {
            let res = app
                .request(
                    Request::get(path)
                        .header(header::COOKIE, &cookie)
                        .header("host", "app.example.com")
                        .header("origin", "https://evil.example.org")
                        .header("sec-fetch-site", "cross-site")
                        .body(Body::empty())
                        .unwrap(),
                )
                .await;
            assert_eq!(res.status, StatusCode::OK, "{path}");
        }
    }

    #[tokio::test]
    async fn csrf_covers_every_api_path_including_unknown_ones() {
        let app = test_app().await;
        let res = app
            .post_json(
                "/api/does-not-exist",
                &json!({}),
                &[
                    ("host", "app.example.com"),
                    ("origin", "https://evil.example.org"),
                ],
            )
            .await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);
    }

    // ---- bearer tokens ----

    async fn token_login(app: &TestApp, password: &str) -> TestResponse {
        let body = json!({ "email": EMAIL, "password": password });
        app.post_json("/api/auth/token", &body, &[]).await
    }

    async fn with_bearer(
        app: &TestApp,
        req: axum::http::request::Builder,
        token: &str,
        body: Option<serde_json::Value>,
    ) -> TestResponse {
        let req = req.header(header::AUTHORIZATION, format!("Bearer {token}"));
        let req = match body {
            Some(b) => req
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(b.to_string())),
            None => req.body(Body::empty()),
        };
        app.request(req.unwrap()).await
    }

    #[tokio::test]
    async fn token_login_authorizes_me_and_a_write_without_a_cookie() {
        let app = test_app().await;
        let user = app.create_user(EMAIL, PW).await;
        let res = token_login(&app, PW).await;
        assert_eq!(res.status, StatusCode::OK, "{}", res.body);
        assert!(res.set_cookies().is_empty());
        let token = res.json()["token"].as_str().unwrap().to_string();
        assert_eq!(token.len(), 43);
        assert_eq!(res.json()["user"], json!({ "id": user.id, "email": EMAIL }));

        let me = with_bearer(&app, Request::get("/api/auth/me"), &token, None).await;
        assert_eq!(me.status, StatusCode::OK);
        assert_eq!(me.json(), json!({ "id": user.id, "email": EMAIL }));

        let w = with_bearer(
            &app,
            Request::put("/api/settings"),
            &token,
            Some(json!({ "step_goal": 9000 })),
        )
        .await;
        assert_eq!(w.status, StatusCode::OK, "{}", w.body);
    }

    #[tokio::test]
    async fn token_login_wrong_password_is_401_and_rate_limited() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        for _ in 0..5 {
            assert_eq!(token_login(&app, "nope nope nope").await.status, 401);
        }
        assert_eq!(token_login(&app, "nope nope nope").await.status, 429);
        // Shares the budget with cookie login.
        assert_eq!(app.login(EMAIL, PW).await.status, 429);
        assert_eq!(session_rows(&app).await, 0);
    }

    #[tokio::test]
    async fn csrf_applies_to_cookies_but_not_bearer() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let cookie = app.login(EMAIL, PW).await.session_cookie_pair();
        let token = token_login(&app, PW).await.json()["token"]
            .as_str()
            .unwrap()
            .to_string();
        let evil = ("origin", "https://evil.example");
        let url = "/api/sync";
        let body = json!({});

        let res = app
            .post_json(
                url,
                &body,
                &[evil, ("cookie", &cookie), ("host", "notes.test")],
            )
            .await;
        assert_eq!(res.status, StatusCode::FORBIDDEN);

        let res = app
            .post_json(
                url,
                &body,
                &[evil, ("authorization", &format!("Bearer {token}"))],
            )
            .await;
        // Past CSRF: the handler answers (not connected), not the 403.
        assert_eq!(res.status, StatusCode::BAD_REQUEST, "{}", res.body);
    }

    #[tokio::test]
    async fn bearer_logout_ends_the_session() {
        let app = test_app().await;
        app.create_user(EMAIL, PW).await;
        let token = token_login(&app, PW).await.json()["token"]
            .as_str()
            .unwrap()
            .to_string();
        let out = with_bearer(&app, Request::post("/api/auth/logout"), &token, None).await;
        assert_eq!(out.status, StatusCode::NO_CONTENT);
        assert_eq!(session_rows(&app).await, 0);
        let me = with_bearer(&app, Request::get("/api/auth/me"), &token, None).await;
        assert_eq!(me.status, StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn a_bearer_header_wins_over_a_cookie() {
        let app = test_app().await;
        let user = app.create_user(EMAIL, PW).await;
        let cookie = app.login(EMAIL, PW).await.session_cookie_pair();
        let token = token_login(&app, PW).await.json()["token"]
            .as_str()
            .unwrap()
            .to_string();

        // Valid cookie, bad bearer: 401, no fallback to the cookie.
        let req = Request::get("/api/auth/me")
            .header(header::COOKIE, &cookie)
            .header(header::AUTHORIZATION, "Bearer not-a-token");
        let res = app.request(req.body(Body::empty()).unwrap()).await;
        assert_eq!(res.status, StatusCode::UNAUTHORIZED);

        // Bad cookie, good bearer: the bearer decides.
        let req = Request::get("/api/auth/me")
            .header(header::COOKIE, "session=garbage")
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        let res = app.request(req.body(Body::empty()).unwrap()).await;
        assert_eq!(res.status, StatusCode::OK);
        assert_eq!(res.json()["id"], user.id);

        // Logout with both deletes only the bearer's session.
        let req = Request::post("/api/auth/logout")
            .header(header::COOKIE, &cookie)
            .header(header::AUTHORIZATION, format!("Bearer {token}"));
        app.request(req.body(Body::empty()).unwrap()).await;
        assert_eq!(session_rows(&app).await, 1);
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            StatusCode::OK
        );
    }
}
