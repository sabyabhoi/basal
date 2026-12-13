//! SQLite side of the Google link and the synced rows. Every write that lands synced data runs
//! in one transaction per data type and first checks the connection is still `connected`, so a
//! sync racing a disconnect cannot write rows back after they were deleted.

use std::collections::BTreeMap;

use chrono::NaiveDate;
use rusqlite::{Connection, OptionalExtension, params};

use super::google::{DailyValue, HrBucket, Scope, SleepRecord};

pub const CONNECTED: &str = "connected";
pub const NEEDS_REAUTH: &str = "needs_reauth";
pub const ACCOUNT_NOT_LINKED: &str = "account_not_linked";

/// Every table that holds synced data. `delete_synced_data` clears them all.
const SYNCED_TABLES: [&str; 5] = [
    "daily_metrics",
    "hourly_steps",
    "heart_rate_5min",
    "sleep_segments",
    "sleep_sessions",
];

/// The link a sync run belongs to. Run-side writes only land while the user's
/// `google_generation` still equals `generation` (no relink or disconnect since the run began).
#[derive(Clone, Copy, Debug)]
pub struct Link {
    pub user: i64,
    pub generation: i64,
}

/// SQL guard for run-side UPDATEs: `?1` is the user id, `?2` the generation.
const SAME_LINK: &str = "(SELECT google_generation FROM users WHERE id = ?1) = ?2";

pub struct ConnectionRow {
    pub generation: i64,
    pub health_user_id: Option<String>,
    pub refresh_token_enc: Vec<u8>,
    pub access_token_enc: Vec<u8>,
    pub access_expires_at: i64,
    pub refresh_expires_at: Option<i64>,
    pub granted: Vec<Scope>,
    pub status: String,
    pub connected_at: i64,
    pub last_sync_at: Option<i64>,
    pub last_sync_error: Option<String>,
    pub backfill_complete: bool,
    pub utc_offset_s: i32,
}

pub fn scopes_to_text(scopes: &[Scope]) -> String {
    scopes.iter().map(|s| s.key()).collect::<Vec<_>>().join(" ")
}

fn scopes_from_text(text: &str) -> Vec<Scope> {
    text.split_whitespace()
        .filter_map(Scope::from_key)
        .collect()
}

pub fn load_connection(c: &Connection, user: i64) -> rusqlite::Result<Option<ConnectionRow>> {
    c.query_row(
        "SELECT g.health_user_id, g.refresh_token_enc, g.access_token_enc, g.access_expires_at,
                g.refresh_expires_at, g.granted_scopes, g.status, g.connected_at, g.last_sync_at,
                g.last_sync_error, g.backfill_complete, g.utc_offset_s, u.google_generation
         FROM google_connections g JOIN users u ON u.id = g.user_id WHERE g.user_id = ?1",
        [user],
        |r| {
            Ok(ConnectionRow {
                generation: r.get(12)?,
                health_user_id: r.get(0)?,
                refresh_token_enc: r.get(1)?,
                access_token_enc: r.get(2)?,
                access_expires_at: r.get(3)?,
                refresh_expires_at: r.get(4)?,
                granted: scopes_from_text(&r.get::<_, String>(5)?),
                status: r.get(6)?,
                connected_at: r.get(7)?,
                last_sync_at: r.get(8)?,
                last_sync_error: r.get(9)?,
                backfill_complete: r.get(10)?,
                utc_offset_s: r.get(11)?,
            })
        },
    )
    .optional()
}

/// Fields written when the OAuth callback finishes.
pub struct NewConnection {
    pub health_user_id: Option<String>,
    pub refresh_token_enc: Vec<u8>,
    pub access_token_enc: Vec<u8>,
    pub access_expires_at: i64,
    pub refresh_expires_at: Option<i64>,
    pub granted: Vec<Scope>,
    pub status: &'static str,
    pub now: i64,
}

/// Inserts or replaces the link and bumps the link generation, which stops any run of the
/// previous link from writing. Linking a different Google Health user than the last one ever
/// linked (kept on `users` across disconnects) deletes the old synced rows, so two people's
/// data never mix. Sync state starts over.
pub fn save_connection(c: &mut Connection, user: i64, n: &NewConnection) -> rusqlite::Result<()> {
    let tx = c.transaction()?;
    let last: Option<String> = tx.query_row(
        "SELECT last_health_user_id FROM users WHERE id = ?1",
        [user],
        |r| r.get(0),
    )?;
    if let (Some(old), Some(new)) = (&last, &n.health_user_id)
        && old != new
    {
        delete_synced_data(&tx, user)?;
    }
    tx.execute(
        "UPDATE users SET google_generation = google_generation + 1,
             last_health_user_id = COALESCE(?2, last_health_user_id)
         WHERE id = ?1",
        params![user, n.health_user_id],
    )?;
    tx.execute(
        "INSERT INTO google_connections (user_id, health_user_id, refresh_token_enc,
             access_token_enc, access_expires_at, refresh_expires_at, granted_scopes, status,
             connected_at, last_sync_at, last_sync_error, backfill_complete)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL, NULL, 0)
         ON CONFLICT (user_id) DO UPDATE SET
             health_user_id = COALESCE(excluded.health_user_id, google_connections.health_user_id),
             refresh_token_enc = excluded.refresh_token_enc,
             access_token_enc = excluded.access_token_enc,
             access_expires_at = excluded.access_expires_at,
             refresh_expires_at = excluded.refresh_expires_at,
             granted_scopes = excluded.granted_scopes,
             status = excluded.status,
             connected_at = excluded.connected_at,
             last_sync_error = NULL,
             backfill_complete = 0",
        params![
            user,
            n.health_user_id,
            n.refresh_token_enc,
            n.access_token_enc,
            n.access_expires_at,
            n.refresh_expires_at,
            scopes_to_text(&n.granted),
            n.status,
            n.now,
        ],
    )?;
    tx.commit()
}

/// Removes the link and bumps the generation, so a running sync stops writing.
pub fn delete_connection(c: &mut Connection, user: i64, delete_data: bool) -> rusqlite::Result<()> {
    let tx = c.transaction()?;
    tx.execute("DELETE FROM google_connections WHERE user_id = ?1", [user])?;
    tx.execute(
        "UPDATE users SET google_generation = google_generation + 1 WHERE id = ?1",
        [user],
    )?;
    if delete_data {
        delete_synced_data(&tx, user)?;
    }
    tx.commit()
}

fn delete_synced_data(c: &Connection, user: i64) -> rusqlite::Result<()> {
    for table in SYNCED_TABLES {
        c.execute(&format!("DELETE FROM {table} WHERE user_id = ?1"), [user])?;
    }
    Ok(())
}

pub fn save_tokens(
    c: &Connection,
    link: Link,
    access_enc: &[u8],
    access_expires_at: i64,
    refresh: Option<(&[u8], Option<i64>)>,
) -> rusqlite::Result<()> {
    c.execute(
        &format!(
            "UPDATE google_connections SET access_token_enc = ?3, access_expires_at = ?4
             WHERE user_id = ?1 AND {SAME_LINK}"
        ),
        params![link.user, link.generation, access_enc, access_expires_at],
    )?;
    if let Some((enc, expires)) = refresh {
        c.execute(
            &format!(
                "UPDATE google_connections SET refresh_token_enc = ?3, refresh_expires_at = ?4
                 WHERE user_id = ?1 AND {SAME_LINK}"
            ),
            params![link.user, link.generation, enc, expires],
        )?;
    }
    Ok(())
}

pub fn set_status(c: &Connection, link: Link, status: &str) -> rusqlite::Result<()> {
    c.execute(
        &format!("UPDATE google_connections SET status = ?3 WHERE user_id = ?1 AND {SAME_LINK}"),
        params![link.user, link.generation, status],
    )?;
    Ok(())
}

pub fn set_granted(c: &Connection, link: Link, granted: &[Scope]) -> rusqlite::Result<()> {
    c.execute(
        &format!(
            "UPDATE google_connections SET granted_scopes = ?3 WHERE user_id = ?1 AND {SAME_LINK}"
        ),
        params![link.user, link.generation, scopes_to_text(granted)],
    )?;
    Ok(())
}

pub fn finish_run(
    c: &Connection,
    link: Link,
    outcome: Result<(i64, bool), &str>,
    utc_offset_s: i32,
) -> rusqlite::Result<()> {
    match outcome {
        Ok((now, backfill_done)) => c.execute(
            &format!(
                "UPDATE google_connections SET last_sync_at = ?3, last_sync_error = NULL,
                     backfill_complete = backfill_complete OR ?4, utc_offset_s = ?5
                 WHERE user_id = ?1 AND {SAME_LINK}"
            ),
            params![link.user, link.generation, now, backfill_done, utc_offset_s],
        )?,
        Err(error) => c.execute(
            &format!(
                "UPDATE google_connections SET last_sync_error = ?3, utc_offset_s = ?4
                 WHERE user_id = ?1 AND {SAME_LINK}"
            ),
            params![link.user, link.generation, error, utc_offset_s],
        )?,
    };
    Ok(())
}

/// Users the scheduler should sync.
pub fn connected_users(c: &Connection) -> rusqlite::Result<Vec<i64>> {
    let mut stmt =
        c.prepare("SELECT user_id FROM google_connections WHERE status = ?1 ORDER BY user_id")?;
    stmt.query_map([CONNECTED], |r| r.get(0))?.collect()
}

fn still_current(c: &Connection, link: Link) -> rusqlite::Result<bool> {
    c.query_row(
        &format!(
            "SELECT EXISTS (SELECT 1 FROM google_connections
                 WHERE user_id = ?1 AND status = ?3 AND {SAME_LINK})"
        ),
        params![link.user, link.generation, CONNECTED],
        |r| r.get(0),
    )
}

/// Runs `f` in a transaction if the run's link is still the current, connected one.
/// `Ok(false)`: disconnected or relinked, nothing written.
fn write(
    c: &mut Connection,
    link: Link,
    f: impl FnOnce(&rusqlite::Transaction) -> rusqlite::Result<()>,
) -> rusqlite::Result<bool> {
    let tx = c.transaction()?;
    if !still_current(&tx, link)? {
        return Ok(false);
    }
    f(&tx)?;
    tx.commit()?;
    Ok(true)
}

pub fn upsert_daily(
    c: &mut Connection,
    link: Link,
    metric: &str,
    values: &[DailyValue],
) -> rusqlite::Result<bool> {
    let user = link.user;
    write(c, link, |tx| {
        let mut stmt = tx.prepare(
            "INSERT INTO daily_metrics (user_id, metric, date, value) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT (user_id, metric, date) DO UPDATE SET value = excluded.value",
        )?;
        for v in values {
            stmt.execute(params![user, metric, v.date.to_string(), v.value])?;
        }
        Ok(())
    })
}

/// Replaces hourly steps for dates in `[from, to)`.
pub fn replace_hourly(
    c: &mut Connection,
    link: Link,
    from: NaiveDate,
    to: NaiveDate,
    hours: &BTreeMap<(NaiveDate, u32), i64>,
) -> rusqlite::Result<bool> {
    let user = link.user;
    write(c, link, |tx| {
        tx.execute(
            "DELETE FROM hourly_steps WHERE user_id = ?1 AND date >= ?2 AND date < ?3",
            params![user, from.to_string(), to.to_string()],
        )?;
        let mut stmt = tx.prepare(
            "INSERT INTO hourly_steps (user_id, date, hour, steps) VALUES (?1, ?2, ?3, ?4)",
        )?;
        for ((date, hour), steps) in hours {
            if *date >= from && *date < to {
                stmt.execute(params![user, date.to_string(), hour, steps])?;
            }
        }
        Ok(())
    })
}

/// Replaces heart-rate buckets starting in `[start, end)`. Buckets are placed on civil dates
/// with `utc_offset_s`, the latest offset seen in other data (rollups carry none).
pub fn replace_heart_rate(
    c: &mut Connection,
    link: Link,
    start: i64,
    end: i64,
    buckets: &[HrBucket],
    utc_offset_s: i32,
) -> rusqlite::Result<bool> {
    let user = link.user;
    write(c, link, |tx| {
        tx.execute(
            "DELETE FROM heart_rate_5min WHERE user_id = ?1 AND start_utc >= ?2 AND start_utc < ?3",
            params![user, start, end],
        )?;
        let mut stmt = tx.prepare(
            "INSERT OR REPLACE INTO heart_rate_5min (user_id, start_utc, utc_offset_s, date, avg, min, max)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
        )?;
        for b in buckets {
            let date = crate::civil::local_date(b.start_utc, utc_offset_s);
            stmt.execute(params![
                user,
                b.start_utc,
                utc_offset_s,
                date.to_string(),
                b.avg,
                b.min,
                b.max
            ])?;
        }
        Ok(())
    })
}

/// Upserts the sessions by id and replaces their segments. Sessions ending on or after `from`
/// that Google no longer returns are deleted, so edits and deletions at Google are mirrored.
pub fn replace_sleep(
    c: &mut Connection,
    link: Link,
    from: NaiveDate,
    records: &[SleepRecord],
) -> rusqlite::Result<bool> {
    let user = link.user;
    write(c, link, |tx| {
        let ids: Vec<&str> = records.iter().map(|r| r.id.as_str()).collect();
        let stale: Vec<String> = {
            let mut stmt =
                tx.prepare("SELECT id FROM sleep_sessions WHERE user_id = ?1 AND date >= ?2")?;
            stmt.query_map(params![user, from.to_string()], |r| r.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?
                .into_iter()
                .filter(|id| !ids.contains(&id.as_str()))
                .collect()
        };
        for id in stale {
            tx.execute(
                "DELETE FROM sleep_sessions WHERE user_id = ?1 AND id = ?2",
                params![user, id],
            )?;
        }
        let mut upsert = tx.prepare(
            "INSERT INTO sleep_sessions (user_id, id, date, start_utc, start_offset_s, end_utc,
                 end_offset_s, kind, is_main, processed, in_bed_min, asleep_min, awake_min,
                 minutes_to_fall_asleep)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
             ON CONFLICT (user_id, id) DO UPDATE SET
                 date = excluded.date, start_utc = excluded.start_utc,
                 start_offset_s = excluded.start_offset_s, end_utc = excluded.end_utc,
                 end_offset_s = excluded.end_offset_s, kind = excluded.kind,
                 is_main = excluded.is_main, processed = excluded.processed,
                 in_bed_min = excluded.in_bed_min, asleep_min = excluded.asleep_min,
                 awake_min = excluded.awake_min,
                 minutes_to_fall_asleep = excluded.minutes_to_fall_asleep",
        )?;
        let mut clear =
            tx.prepare("DELETE FROM sleep_segments WHERE user_id = ?1 AND session_id = ?2")?;
        let mut seg = tx.prepare(
            "INSERT OR REPLACE INTO sleep_segments (user_id, session_id, start_utc, end_utc, stage)
             VALUES (?1, ?2, ?3, ?4, ?5)",
        )?;
        for r in records {
            upsert.execute(params![
                user,
                r.id,
                r.date.to_string(),
                r.start_utc,
                r.start_offset_s,
                r.end_utc,
                r.end_offset_s,
                r.kind.as_str(),
                r.is_main,
                r.processed,
                r.in_bed_min,
                r.asleep_min,
                r.awake_min,
                r.minutes_to_fall_asleep,
            ])?;
            clear.execute(params![user, r.id])?;
            for s in &r.segments {
                seg.execute(params![user, r.id, s.start_utc, s.end_utc, s.stage])?;
            }
        }
        Ok(())
    })
}

/// Earliest end date of a session still marked `processed = false`, not before `floor`.
pub fn earliest_unprocessed_sleep(
    c: &Connection,
    user: i64,
    floor: NaiveDate,
) -> rusqlite::Result<Option<NaiveDate>> {
    let d: Option<String> = c.query_row(
        "SELECT MIN(date) FROM sleep_sessions WHERE user_id = ?1 AND processed = 0 AND date >= ?2",
        params![user, floor.to_string()],
        |r| r.get(0),
    )?;
    Ok(d.and_then(|d| d.parse().ok()))
}
