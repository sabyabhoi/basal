//! CSRF defence for the JSON API. The session cookie is `SameSite=Lax`; this adds the checks
//! that do not rely on the browser's cookie policy alone.

use axum::{
    body::HttpBody,
    extract::Request,
    http::{HeaderMap, Method, header},
    middleware::Next,
    response::Response,
};

use crate::error::AppError;

/// Middleware for every `/api` request that is not GET, HEAD or OPTIONS:
///
/// 1. If `Origin` is present, its host[:port] must equal the `Host` header (403).
/// 2. If `Origin` is absent, `Sec-Fetch-Site`, when present, must be `same-origin` or `none`
///    (403). Clients that send neither header (curl, scripts) pass: a browser always sends one.
/// 3. A request with a body must be `Content-Type: application/json` (415). That stops forms
///    and `text/plain` cross-site posts, which need no preflight.
///
/// Relies on `Host` reaching the app unchanged, which Caddy's `reverse_proxy` does.
pub async fn check(req: Request, next: Next) -> Result<Response, AppError> {
    // Bearer requests carry no ambient credential, so there is nothing to forge.
    if !matches!(*req.method(), Method::GET | Method::HEAD | Method::OPTIONS)
        && crate::auth::bearer(req.headers()).is_none()
    {
        check_headers(
            req.headers(),
            req.uri().authority(),
            !req.body().is_end_stream(),
        )?;
    }
    Ok(next.run(req).await)
}

fn check_headers(
    headers: &HeaderMap,
    uri_authority: Option<&axum::http::uri::Authority>,
    has_body: bool,
) -> Result<(), AppError> {
    if let Some(origin) = headers.get(header::ORIGIN) {
        let host = headers
            .get(header::HOST)
            .and_then(|h| h.to_str().ok())
            .or(uri_authority.map(|a| a.as_str()));
        let same = matches!((origin.to_str().ok().and_then(origin_authority), host),
            (Some(o), Some(h)) if o.eq_ignore_ascii_case(h));
        if !same {
            return Err(AppError::Forbidden);
        }
    } else if let Some(site) = headers.get("sec-fetch-site")
        && !matches!(site.as_bytes(), b"same-origin" | b"none")
    {
        return Err(AppError::Forbidden);
    }

    if has_body && !is_json(headers) {
        return Err(AppError::UnsupportedMediaType);
    }
    Ok(())
}

/// `host[:port]` of an `http(s)://host[:port]` origin. `null`, other schemes and anything with
/// a path, userinfo or query yield `None`.
fn origin_authority(origin: &str) -> Option<&str> {
    let (scheme, authority) = origin.split_once("://")?;
    let clean = !authority.is_empty() && !authority.contains(['/', '?', '#', '@']);
    (matches!(scheme, "http" | "https") && clean).then_some(authority)
}

/// Exactly `application/json`, parameters (`; charset=utf-8`) allowed.
fn is_json(headers: &HeaderMap) -> bool {
    headers
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.split(';').next())
        .is_some_and(|essence| essence.trim().eq_ignore_ascii_case("application/json"))
}

#[cfg(test)]
mod tests {
    use axum::{
        Router,
        body::Body,
        http::{Request, StatusCode},
        middleware,
        routing::{get, post},
    };
    use tower::ServiceExt;

    use super::*;

    fn app() -> Router {
        Router::new()
            .route("/x", post(|| async { "ok" }).get(|| async { "ok" }))
            .route("/get-only", get(|| async { "ok" }))
            .layer(middleware::from_fn(check))
    }

    async fn status(req: Request<Body>) -> StatusCode {
        app().oneshot(req).await.unwrap().status()
    }

    fn post_with(headers: &[(&str, &str)], body: &'static str) -> Request<Body> {
        let mut b = Request::post("/x").header("host", "app.example.com");
        for (k, v) in headers {
            b = b.header(*k, *v);
        }
        b.body(Body::from(body)).unwrap()
    }

    const JSON: (&str, &str) = ("content-type", "application/json");

    #[tokio::test]
    async fn matching_origin_passes() {
        for origin in ["https://app.example.com", "http://APP.example.com"] {
            let req = post_with(&[("origin", origin), JSON], "{}");
            assert_eq!(status(req).await, StatusCode::OK, "{origin}");
        }
        let req = Request::post("/x")
            .header("host", "localhost:5173")
            .header("origin", "http://localhost:5173")
            .header(JSON.0, JSON.1)
            .body(Body::from("{}"))
            .unwrap();
        assert_eq!(
            status(req).await,
            StatusCode::OK,
            "port is part of the match"
        );
    }

    #[tokio::test]
    async fn mismatched_origin_is_forbidden() {
        for origin in [
            "https://evil.example.org",
            "https://app.example.com:8443",
            "https://app.example.com.evil.org",
            "https://evil.org/app.example.com",
            "https://app.example.com@evil.org",
            "https://app.example.com/",
            "null",
            "",
            "ftp://app.example.com",
        ] {
            let req = post_with(&[("origin", origin), JSON], "{}");
            assert_eq!(status(req).await, StatusCode::FORBIDDEN, "{origin:?}");
        }
    }

    #[tokio::test]
    async fn origin_wins_over_sec_fetch_site() {
        // A matching Origin is enough; a mismatching one fails even with same-origin.
        let ok = post_with(
            &[
                ("origin", "https://app.example.com"),
                ("sec-fetch-site", "cross-site"),
                JSON,
            ],
            "{}",
        );
        assert_eq!(status(ok).await, StatusCode::OK);
        let bad = post_with(
            &[
                ("origin", "https://evil.org"),
                ("sec-fetch-site", "same-origin"),
                JSON,
            ],
            "{}",
        );
        assert_eq!(status(bad).await, StatusCode::FORBIDDEN);
    }

    #[tokio::test]
    async fn without_origin_sec_fetch_site_decides() {
        for (site, expected) in [
            ("same-origin", StatusCode::OK),
            ("none", StatusCode::OK),
            ("cross-site", StatusCode::FORBIDDEN),
            ("same-site", StatusCode::FORBIDDEN),
            ("bogus", StatusCode::FORBIDDEN),
        ] {
            let req = post_with(&[("sec-fetch-site", site), JSON], "{}");
            assert_eq!(status(req).await, expected, "{site}");
        }
        // Neither header: a non-browser client.
        assert_eq!(status(post_with(&[JSON], "{}")).await, StatusCode::OK);
    }

    #[tokio::test]
    async fn body_needs_a_json_content_type() {
        for ct in [
            "text/plain",
            "application/x-www-form-urlencoded",
            "multipart/form-data; boundary=x",
            "application/jsonx",
            "application/vnd.api+json",
        ] {
            let req = post_with(&[("content-type", ct)], "a=b");
            assert_eq!(
                status(req).await,
                StatusCode::UNSUPPORTED_MEDIA_TYPE,
                "{ct}"
            );
        }
        let req = post_with(&[], "{}");
        assert_eq!(
            status(req).await,
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "missing"
        );

        for ct in [
            "application/json",
            "Application/JSON",
            "application/json; charset=utf-8",
        ] {
            let req = post_with(&[("content-type", ct)], "{}");
            assert_eq!(status(req).await, StatusCode::OK, "{ct}");
        }
    }

    #[tokio::test]
    async fn empty_body_needs_no_content_type() {
        let req = Request::post("/x")
            .header("host", "app.example.com")
            .body(Body::empty())
            .unwrap();
        assert_eq!(status(req).await, StatusCode::OK);
    }

    #[tokio::test]
    async fn origin_check_runs_before_content_type() {
        let req = post_with(
            &[
                ("origin", "https://evil.org"),
                ("content-type", "text/plain"),
            ],
            "x",
        );
        assert_eq!(status(req).await, StatusCode::FORBIDDEN);
    }

    #[tokio::test]
    async fn every_unsafe_method_is_checked() {
        for method in ["POST", "PUT", "PATCH", "DELETE"] {
            let req = Request::builder()
                .method(method)
                .uri("/x")
                .header("host", "app.example.com")
                .header("origin", "https://evil.org")
                .body(Body::empty())
                .unwrap();
            assert_eq!(status(req).await, StatusCode::FORBIDDEN, "{method}");
        }
    }

    #[tokio::test]
    async fn safe_methods_are_not_checked() {
        for (method, uri) in [
            ("GET", "/get-only"),
            ("HEAD", "/get-only"),
            ("OPTIONS", "/x"),
        ] {
            let req = Request::builder()
                .method(method)
                .uri(uri)
                .header("host", "app.example.com")
                .header("origin", "https://evil.org")
                .header("sec-fetch-site", "cross-site")
                .body(Body::empty())
                .unwrap();
            // Whatever the router answers (200, or 405 for OPTIONS), never the CSRF 403/415.
            let s = status(req).await;
            assert_ne!(s, StatusCode::FORBIDDEN, "{method}");
            assert_ne!(s, StatusCode::UNSUPPORTED_MEDIA_TYPE, "{method}");
        }
    }
}
