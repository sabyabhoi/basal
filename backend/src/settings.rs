//! Per-user settings. v1 has one: the daily step goal.

use axum::{Json, extract::State};
use rusqlite::OptionalExtension;
use serde::{Deserialize, Serialize};

use crate::{auth::AuthUser, db, error::AppError, json::ApiJson, state::AppState};

pub const DEFAULT_STEP_GOAL: i64 = 8000;
const STEP_GOAL_RANGE: std::ops::RangeInclusive<i64> = 1000..=50_000;

#[derive(Serialize, Deserialize)]
pub struct Settings {
    pub step_goal: i64,
}

pub async fn step_goal(state: &AppState, user: i64) -> Result<i64, AppError> {
    let goal: Option<i64> = db::with_conn(&state.db, move |c| {
        c.query_row(
            "SELECT step_goal FROM user_settings WHERE user_id = ?1",
            [user],
            |r| r.get(0),
        )
        .optional()
    })
    .await?;
    Ok(goal.unwrap_or(DEFAULT_STEP_GOAL))
}

pub async fn get(
    user: AuthUser,
    State(state): State<AppState>,
) -> Result<Json<Settings>, AppError> {
    Ok(Json(Settings {
        step_goal: step_goal(&state, user.id).await?,
    }))
}

pub async fn put(
    user: AuthUser,
    State(state): State<AppState>,
    ApiJson(s): ApiJson<Settings>,
) -> Result<Json<Settings>, AppError> {
    if !STEP_GOAL_RANGE.contains(&s.step_goal) {
        return Err(AppError::BadRequest(
            "step_goal must be between 1000 and 50000".into(),
        ));
    }
    let goal = s.step_goal;
    db::with_conn(&state.db, move |c| {
        c.execute(
            "INSERT INTO user_settings (user_id, step_goal) VALUES (?1, ?2)
             ON CONFLICT (user_id) DO UPDATE SET step_goal = excluded.step_goal",
            rusqlite::params![user.id, goal],
        )
    })
    .await?;
    Ok(Json(s))
}
