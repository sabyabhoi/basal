use axum::{
    Json,
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde_json::json;

use crate::db::DbError;

#[derive(Debug, thiserror::Error)]
pub enum AppError {
    #[error("not found")]
    NotFound,
    #[error("{0}")]
    BadRequest(String),
    /// No valid session. Returned by the `AuthUser` extractor.
    #[error("unauthorized")]
    Unauthorized,
    /// Login failed. One message for a wrong password and an unknown email.
    #[error("invalid email or password")]
    InvalidCredentials,
    /// CSRF check failed.
    #[error("forbidden")]
    Forbidden,
    #[error("content-type must be application/json")]
    UnsupportedMediaType,
    #[error("too many attempts, try again later")]
    TooManyRequests { retry_after_secs: u64 },
    /// The server has no Google OAuth client configured.
    #[error("google health is not configured")]
    GoogleNotConfigured,
    #[error(transparent)]
    Db(#[from] DbError),
    /// An internal failure that is not a database error. The detail is logged, never sent.
    #[error("{0}")]
    Internal(String),
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let (status, message) = match &self {
            Self::NotFound => (StatusCode::NOT_FOUND, self.to_string()),
            Self::BadRequest(msg) => (StatusCode::BAD_REQUEST, msg.clone()),
            Self::Unauthorized | Self::InvalidCredentials => {
                (StatusCode::UNAUTHORIZED, self.to_string())
            }
            Self::Forbidden => (StatusCode::FORBIDDEN, self.to_string()),
            Self::UnsupportedMediaType => (StatusCode::UNSUPPORTED_MEDIA_TYPE, self.to_string()),
            Self::GoogleNotConfigured => (StatusCode::SERVICE_UNAVAILABLE, self.to_string()),
            Self::TooManyRequests { retry_after_secs } => {
                let mut res = (
                    StatusCode::TOO_MANY_REQUESTS,
                    Json(json!({ "error": self.to_string() })),
                )
                    .into_response();
                res.headers_mut()
                    .insert(header::RETRY_AFTER, HeaderValue::from(*retry_after_secs));
                return res;
            }
            Self::Db(_) | Self::Internal(_) => {
                tracing::error!(error = %self, "internal error");
                (
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "internal server error".to_string(),
                )
            }
        };
        (status, Json(json!({ "error": message }))).into_response()
    }
}

#[cfg(test)]
mod tests {
    use http_body_util::BodyExt;

    use super::*;

    async fn render(err: AppError) -> (StatusCode, serde_json::Value) {
        let res = err.into_response();
        let status = res.status();
        let body = res.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&body).unwrap())
    }

    #[tokio::test]
    async fn client_errors_expose_message() {
        let (status, body) = render(AppError::BadRequest("name is empty".into())).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        assert_eq!(body, json!({ "error": "name is empty" }));

        let (status, body) = render(AppError::NotFound).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        assert_eq!(body, json!({ "error": "not found" }));
    }

    #[tokio::test]
    async fn auth_errors_have_fixed_statuses_and_messages() {
        for (err, status, message) in [
            (AppError::Unauthorized, 401, "unauthorized"),
            (
                AppError::InvalidCredentials,
                401,
                "invalid email or password",
            ),
            (AppError::Forbidden, 403, "forbidden"),
            (
                AppError::GoogleNotConfigured,
                503,
                "google health is not configured",
            ),
            (
                AppError::UnsupportedMediaType,
                415,
                "content-type must be application/json",
            ),
        ] {
            let (got_status, body) = render(err).await;
            assert_eq!(got_status.as_u16(), status);
            assert_eq!(body, json!({ "error": message }));
        }
    }

    #[tokio::test]
    async fn too_many_requests_sets_retry_after() {
        let res = AppError::TooManyRequests {
            retry_after_secs: 42,
        }
        .into_response();
        assert_eq!(res.status(), StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(res.headers()[header::RETRY_AFTER], "42");
        let body = res.into_body().collect().await.unwrap().to_bytes();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&body).unwrap(),
            json!({ "error": "too many attempts, try again later" })
        );
    }

    #[tokio::test]
    async fn internal_errors_are_generic() {
        let err = AppError::Db(DbError::SchemaTooNew {
            found: 9,
            supported: 1,
        });
        let (status, body) = render(err).await;
        assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR);
        assert_eq!(body, json!({ "error": "internal server error" }));

        let (status, body) = render(AppError::Internal("rng exploded: secret".into())).await;
        assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR);
        assert_eq!(body, json!({ "error": "internal server error" }));
    }
}
