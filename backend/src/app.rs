use axum::{
    Json, Router,
    http::Request,
    middleware,
    routing::{any, delete, get, post},
};
use serde::Serialize;
use tower_http::{compression::CompressionLayer, trace::TraceLayer};

use crate::{auth, connection, csrf, error::AppError, read, settings, state::AppState};

#[derive(Serialize)]
pub struct Health {
    pub status: String,
}

async fn healthz() -> Json<Health> {
    Json(Health {
        status: "ok".into(),
    })
}

/// Add new API routes here, with full `/api/...` paths. The catch-alls give every other
/// path a JSON 404; specific routes take precedence. The CSRF layer at the end covers every
/// route above it, so add routes above the layer.
/// Protect a route by taking `auth::AuthUser` as a handler argument.
fn api_routes() -> Router<AppState> {
    Router::new()
        .route("/api/healthz", get(healthz))
        .route("/api/auth/login", post(auth::login))
        .route("/api/auth/token", post(auth::token))
        .route("/api/auth/logout", post(auth::logout))
        .route("/api/auth/me", get(auth::me))
        .route("/api/connection", get(connection::get_connection))
        .route("/api/google/connect", post(connection::connect))
        .route("/api/google/callback", get(connection::callback))
        .route("/api/google/complete", post(connection::complete))
        .route("/api/google/connection", delete(connection::disconnect))
        .route("/api/sync", post(connection::sync_now))
        .route("/api/settings", get(settings::get).put(settings::put))
        .route("/api/today", get(read::today))
        .route("/api/sleep", get(read::sleep))
        .route("/api/steps", get(read::steps))
        .route("/api/heart-rate", get(read::heart_rate))
        .route("/api/series/{metric}", get(read::series))
        .route("/api", any(api_not_found))
        .route("/api/", any(api_not_found))
        .route("/api/{*rest}", any(api_not_found))
        .layer(middleware::from_fn(csrf::check))
}

async fn api_not_found() -> AppError {
    AppError::NotFound
}

/// There is no web frontend: everything outside `/api` is a JSON 404 too.
pub fn build_app(state: AppState) -> Router {
    api_routes()
        .fallback(api_not_found)
        .layer(CompressionLayer::new())
        // Path only: query strings can hold the OAuth `code` and `state`.
        .layer(TraceLayer::new_for_http().make_span_with(|req: &Request<_>| {
            tracing::debug_span!("request", method = %req.method(), path = req.uri().path())
        }))
        .with_state(state)
}

#[cfg(test)]
mod tests {
    use axum::http::{StatusCode, header};

    use crate::test_util::test_app;

    #[tokio::test]
    async fn healthz() {
        let app = test_app().await;
        let res = app.get("/api/healthz").await;
        assert_eq!(res.status, StatusCode::OK);
        assert_eq!(res.json(), serde_json::json!({ "status": "ok" }));
    }

    #[tokio::test]
    async fn unknown_paths_are_json_404() {
        let app = test_app().await;
        for path in ["/api/x", "/api/x/y", "/api", "/api/", "/", "/index.html"] {
            let res = app.get(path).await;
            assert_eq!(res.status, StatusCode::NOT_FOUND, "{path}");
            assert_eq!(
                res.headers[header::CONTENT_TYPE],
                "application/json",
                "{path}"
            );
            assert_eq!(
                res.json(),
                serde_json::json!({ "error": "not found" }),
                "{path}"
            );
        }
    }

    #[tokio::test]
    async fn responses_are_gzipped_on_request() {
        let app = test_app().await;
        let token = app.token("me@example.com", "correct horse battery").await;
        let res = app
            .request(
                axum::http::Request::get("/api/series/steps?from=2026-01-01&to=2026-12-31")
                    .header(header::ACCEPT_ENCODING, "gzip")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(axum::body::Body::empty())
                    .unwrap(),
            )
            .await;
        assert_eq!(res.headers[header::CONTENT_ENCODING], "gzip");
    }
}
