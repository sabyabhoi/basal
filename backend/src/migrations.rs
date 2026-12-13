use rusqlite::{Connection, TransactionBehavior};

use crate::db::DbError;

/// Append only. Entry `i` takes the schema from version `i` to `i + 1`, tracked in `PRAGMA user_version`.
const MIGRATIONS: &[&str] = &[
    include_str!("../migrations/0001_init.sql"),
    include_str!("../migrations/0002_auth.sql"),
    include_str!("../migrations/0003_health.sql"),
    include_str!("../migrations/0004_link_safety.sql"),
];

pub const LATEST: u32 = MIGRATIONS.len() as u32;

pub fn version(conn: &Connection) -> rusqlite::Result<u32> {
    conn.query_row("PRAGMA user_version", [], |r| r.get(0))
}

/// Applies pending migrations, each in its own transaction. Safe to call on every startup.
pub fn run(conn: &mut Connection) -> Result<(), DbError> {
    let current = version(conn)?;
    if current > LATEST {
        return Err(DbError::SchemaTooNew {
            found: current,
            supported: LATEST,
        });
    }
    for (i, sql) in (0..LATEST).zip(MIGRATIONS).skip(current as usize) {
        // IMMEDIATE takes the write lock up front; the re-check covers a concurrent process
        // that applied this migration while we waited for the lock.
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if version(&tx)? > i {
            continue;
        }
        tx.execute_batch(sql)?;
        tx.pragma_update(None, "user_version", i + 1)?;
        tx.commit()?;
        tracing::info!(version = i + 1, "applied migration");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runs_and_is_idempotent() {
        let mut conn = Connection::open_in_memory().unwrap();
        assert_eq!(version(&conn).unwrap(), 0);

        run(&mut conn).unwrap();
        assert_eq!(version(&conn).unwrap(), LATEST);
        conn.execute("INSERT INTO meta (key, value) VALUES ('k', 'v')", [])
            .unwrap();

        run(&mut conn).unwrap();
        assert_eq!(version(&conn).unwrap(), LATEST);
        let n: i64 = conn
            .query_row("SELECT COUNT(*) FROM meta", [], |r| r.get(0))
            .unwrap();
        assert_eq!(n, 1, "second run must not touch existing data");
    }

    #[test]
    fn failed_migration_rolls_back() {
        let mut conn = Connection::open_in_memory().unwrap();
        // Pre-create the table so 0001 fails midway; version must stay 0.
        conn.execute_batch("CREATE TABLE meta (x)").unwrap();
        assert!(run(&mut conn).is_err());
        assert_eq!(version(&conn).unwrap(), 0);
    }

    #[test]
    fn newer_database_is_rejected() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "user_version", LATEST + 1)
            .unwrap();
        assert!(matches!(run(&mut conn), Err(DbError::SchemaTooNew { .. })));
    }
}
