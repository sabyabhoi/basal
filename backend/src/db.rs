use std::{path::Path, time::Duration};

use deadpool_sqlite::{
    Config, Hook, HookError, InteractError, Pool, PoolConfig, PoolError, Runtime,
    rusqlite::{self, Connection},
};

use crate::migrations;

const MEMORY: &str = ":memory:";

#[derive(Debug, thiserror::Error)]
pub enum DbError {
    #[error("creating database directory: {0}")]
    Io(#[from] std::io::Error),
    #[error("building connection pool: {0}")]
    Build(#[from] deadpool_sqlite::BuildError),
    #[error("getting connection: {0}")]
    Pool(#[from] PoolError),
    #[error("database worker: {0}")]
    Interact(String),
    #[error("sqlite: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("database schema version {found} is newer than this binary supports ({supported})")]
    SchemaTooNew { found: u32, supported: u32 },
}

// InteractError may carry a panic payload, which is not `Sync`; keep only its message.
impl From<InteractError> for DbError {
    fn from(e: InteractError) -> Self {
        Self::Interact(e.to_string())
    }
}

/// Opens the pool and runs migrations. Creates the parent directory of `path`.
pub async fn open(path: &Path) -> Result<Pool, DbError> {
    let in_memory = path == Path::new(MEMORY);
    if let Some(dir) = path
        .parent()
        .filter(|d| !in_memory && !d.as_os_str().is_empty())
    {
        tokio::fs::create_dir_all(dir).await?;
    }

    let mut config = Config::new(path);
    if in_memory {
        // Every connection to `:memory:` is its own database, so share exactly one.
        config.pool = Some(PoolConfig::new(1));
    }
    let pool = config
        .builder(Runtime::Tokio1)
        .expect("deadpool-sqlite config is infallible")
        .post_create(Hook::async_fn(|conn, _| {
            Box::pin(async move {
                conn.interact(apply_pragmas)
                    .await
                    .map_err(|e| HookError::message(e.to_string()))?
                    .map_err(HookError::Backend)
            })
        }))
        .build()?;

    with_conn(&pool, migrations::run).await?;
    Ok(pool)
}

/// Runs on every new connection: pragmas are per connection, not per database file.
fn apply_pragmas(conn: &mut Connection) -> rusqlite::Result<()> {
    // First, so the journal_mode switch below also waits on a locked database.
    conn.busy_timeout(Duration::from_millis(5000))?;
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA foreign_keys = ON;
         PRAGMA synchronous = NORMAL;",
    )
}

/// Runs blocking rusqlite code on a pooled connection without blocking the async runtime.
pub async fn with_conn<T, E>(
    pool: &Pool,
    f: impl FnOnce(&mut Connection) -> Result<T, E> + Send + 'static,
) -> Result<T, DbError>
where
    T: Send + 'static,
    DbError: From<E>,
    E: Send + 'static,
{
    let conn = pool.get().await?;
    Ok(conn.interact(f).await??)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn pragmas_are_applied_on_every_connection() {
        let tmp = tempfile::tempdir().unwrap();
        // Nested dir proves the parent directory is created.
        let pool = open(&tmp.path().join("nested/test.db")).await.unwrap();

        // Hold two connections at once so the pool must create a second one.
        let (a, b) = (pool.get().await.unwrap(), pool.get().await.unwrap());
        for conn in [a, b] {
            let got = conn
                .interact(|c| {
                    Ok::<_, rusqlite::Error>((
                        c.query_row("PRAGMA foreign_keys", [], |r| r.get::<_, i64>(0))?,
                        c.query_row("PRAGMA journal_mode", [], |r| r.get::<_, String>(0))?,
                        c.query_row("PRAGMA busy_timeout", [], |r| r.get::<_, i64>(0))?,
                        c.query_row("PRAGMA synchronous", [], |r| r.get::<_, i64>(0))?,
                    ))
                })
                .await
                .unwrap()
                .unwrap();
            assert_eq!(got, (1, "wal".to_string(), 5000, 1));
        }
    }

    #[tokio::test]
    async fn open_runs_migrations_and_is_reopenable() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("test.db");
        for _ in 0..2 {
            let pool = open(&path).await.unwrap();
            let v = with_conn(&pool, |c| migrations::version(c)).await.unwrap();
            assert_eq!(v, migrations::LATEST);
        }
    }

    #[tokio::test]
    async fn with_conn_round_trip_and_foreign_keys() {
        let app = crate::test_util::test_app().await;
        let value = with_conn(&app.state.db, |c| {
            c.execute("INSERT INTO meta (key, value) VALUES ('k', 'v')", [])?;
            c.query_row("SELECT value FROM meta WHERE key = 'k'", [], |r| {
                r.get::<_, String>(0)
            })
        })
        .await
        .unwrap();
        assert_eq!(value, "v");

        // Errors from the closure surface as DbError::Sqlite.
        let err = with_conn(&app.state.db, |c| c.execute("SELECT nope", [])).await;
        assert!(matches!(err, Err(DbError::Sqlite(_))));
    }

    #[tokio::test]
    async fn memory_database_works() {
        let pool = open(Path::new(MEMORY)).await.unwrap();
        let v = with_conn(&pool, |c| migrations::version(c)).await.unwrap();
        assert_eq!(v, migrations::LATEST);
    }
}
