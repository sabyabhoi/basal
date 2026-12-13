//! JSON request body extractor whose rejections use the app's `{ "error": ... }` shape.

use axum::{
    Json,
    extract::{FromRequest, Request},
};
use serde::de::DeserializeOwned;

use crate::error::AppError;

/// Use instead of `axum::Json` for request bodies. A malformed body answers 400 with a fixed
/// message; parser detail stays out of the response.
pub struct ApiJson<T>(pub T);

impl<S: Send + Sync, T: DeserializeOwned> FromRequest<S> for ApiJson<T> {
    type Rejection = AppError;

    async fn from_request(req: Request, state: &S) -> Result<Self, Self::Rejection> {
        match Json::<T>::from_request(req, state).await {
            Ok(Json(value)) => Ok(Self(value)),
            Err(_) => Err(AppError::BadRequest("invalid request body".into())),
        }
    }
}
