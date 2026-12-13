use std::sync::{Arc, Mutex};

use deadpool_sqlite::Pool;

use crate::{
    config::Config,
    rate_limit::{LoginLimiter, SystemClock},
    sync::{Engine, Tuning, google::GoogleClient},
};

#[derive(Clone)]
pub struct AppState {
    pub db: Pool,
    pub config: Arc<Config>,
    /// Never hold the lock across an `.await`.
    pub login_limiter: Arc<Mutex<LoginLimiter>>,
    /// `None` when the Google variables are unset: Google endpoints answer 503.
    pub google: Option<Arc<Engine>>,
}

impl AppState {
    /// Production state: the real Google client when configured.
    pub fn new(db: Pool, config: Config) -> Self {
        let google = config.google.clone().map(|g| {
            Engine::new(
                db.clone(),
                g.clone(),
                Arc::new(GoogleClient::new(g)),
                Tuning::default(),
            )
        });
        Self {
            db,
            config: Arc::new(config),
            login_limiter: Arc::new(Mutex::new(LoginLimiter::new(Arc::new(SystemClock)))),
            google,
        }
    }
}
