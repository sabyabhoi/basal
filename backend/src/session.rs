//! Server-side sessions. The cookie carries a random token; only its SHA-256 is stored, so a
//! leaked database or backup cannot be replayed as a login.
//!
//! All times are unix seconds UTC. Functions take `now` so tests control the clock.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use deadpool_sqlite::Pool;
use rusqlite::{Connection, OptionalExtension};
use sha2::{Digest, Sha256};

use crate::db::{self, DbError};

/// Sessions last 30 days from last use.
pub const TTL_SECS: i64 = 30 * 24 * 60 * 60;
/// A session's expiry is only pushed forward when it was last seen longer ago than this, so
/// ordinary requests do not write.
const REFRESH_AFTER_SECS: i64 = 60 * 60;
const TOKEN_BYTES: usize = 32;
/// Length of `TOKEN_BYTES` bytes as unpadded base64.
const TOKEN_CHARS: usize = 43;
const PURGE_INTERVAL: Duration = Duration::from_secs(60 * 60);

pub type TokenHash = [u8; 32];

pub struct NewToken {
    /// The cookie value. Shown to the client once, never stored.
    pub value: String,
    pub hash: TokenHash,
}

/// The user a session belongs to.
pub struct SessionUser {
    pub id: i64,
    pub email: String,
}

pub fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

/// 32 bytes from the OS CSPRNG, base64url without padding.
pub fn generate_token() -> Result<NewToken, getrandom::Error> {
    let mut bytes = [0u8; TOKEN_BYTES];
    getrandom::fill(&mut bytes)?;
    Ok(NewToken {
        value: URL_SAFE_NO_PAD.encode(bytes),
        hash: Sha256::digest(bytes).into(),
    })
}

/// Hash for a cookie value, or `None` when it cannot be a token we issued.
pub fn hash_cookie_value(value: &str) -> Option<TokenHash> {
    if value.len() != TOKEN_CHARS {
        return None;
    }
    let bytes = URL_SAFE_NO_PAD.decode(value).ok()?;
    (bytes.len() == TOKEN_BYTES).then(|| Sha256::digest(&bytes).into())
}

pub fn create(conn: &Connection, user_id: i64, hash: &TokenHash, now: i64) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO sessions (token_hash, user_id, created_at, last_seen_at, expires_at)
         VALUES (?1, ?2, ?3, ?3, ?4)",
        rusqlite::params![&hash[..], user_id, now, now + TTL_SECS],
    )?;
    Ok(())
}

/// Finds the live session for `hash`. An expired one is deleted and reported as absent. A live
/// one idle for over an hour gets its expiry pushed out (sliding window).
pub fn lookup(
    conn: &Connection,
    hash: &TokenHash,
    now: i64,
) -> rusqlite::Result<Option<SessionUser>> {
    let row = conn
        .query_row(
            "SELECT s.id, s.last_seen_at, s.expires_at, u.id, u.email
             FROM sessions s JOIN users u ON u.id = s.user_id
             WHERE s.token_hash = ?1",
            [&hash[..]],
            |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, i64>(1)?,
                    r.get::<_, i64>(2)?,
                    SessionUser {
                        id: r.get(3)?,
                        email: r.get(4)?,
                    },
                ))
            },
        )
        .optional()?;
    let Some((session_id, last_seen_at, expires_at, user)) = row else {
        return Ok(None);
    };
    if expires_at <= now {
        conn.execute("DELETE FROM sessions WHERE id = ?1", [session_id])?;
        return Ok(None);
    }
    if now - last_seen_at > REFRESH_AFTER_SECS {
        conn.execute(
            "UPDATE sessions SET last_seen_at = ?1, expires_at = ?2 WHERE id = ?3",
            rusqlite::params![now, now + TTL_SECS, session_id],
        )?;
    }
    Ok(Some(user))
}

pub fn delete(conn: &Connection, hash: &TokenHash) -> rusqlite::Result<()> {
    conn.execute("DELETE FROM sessions WHERE token_hash = ?1", [&hash[..]])?;
    Ok(())
}

/// Returns how many sessions were removed.
pub fn delete_for_user(conn: &Connection, user_id: i64) -> rusqlite::Result<usize> {
    conn.execute("DELETE FROM sessions WHERE user_id = ?1", [user_id])
}

/// Returns how many sessions were removed.
pub fn purge_expired(conn: &Connection, now: i64) -> rusqlite::Result<usize> {
    conn.execute("DELETE FROM sessions WHERE expires_at <= ?1", [now])
}

/// Runs in the background for the life of the process, deleting expired sessions and
/// OAuth states hourly.
pub fn spawn_purge_task(pool: Pool) {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(PURGE_INTERVAL);
        loop {
            tick.tick().await;
            match purge_once(&pool).await {
                Ok(0) => {}
                Ok(n) => tracing::info!(deleted = n, "purged expired sessions"),
                Err(e) => tracing::warn!(error = %e, "purging expired sessions failed"),
            }
        }
    });
}

/// Expired sessions and expired OAuth states.
async fn purge_once(pool: &Pool) -> Result<usize, DbError> {
    let now = unix_now();
    db::with_conn(pool, move |c| {
        Ok::<_, rusqlite::Error>(
            purge_expired(c, now)? + crate::connection::purge_expired_states(c, now)?,
        )
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::migrations;

    const NOW: i64 = 1_800_000_000;

    fn conn() -> Connection {
        let mut c = Connection::open_in_memory().unwrap();
        c.pragma_update(None, "foreign_keys", true).unwrap();
        migrations::run(&mut c).unwrap();
        c
    }

    fn add_user(c: &Connection, email: &str) -> i64 {
        c.execute(
            "INSERT INTO users (email, password_hash, created_at) VALUES (?1, 'x', 0)",
            [email],
        )
        .unwrap();
        c.last_insert_rowid()
    }

    /// Session for a fresh token, with explicit timestamps.
    fn add_session(c: &Connection, user_id: i64, last_seen_at: i64, expires_at: i64) -> TokenHash {
        let token = generate_token().unwrap();
        c.execute(
            "INSERT INTO sessions (token_hash, user_id, created_at, last_seen_at, expires_at)
             VALUES (?1, ?2, 0, ?3, ?4)",
            rusqlite::params![&token.hash[..], user_id, last_seen_at, expires_at],
        )
        .unwrap();
        token.hash
    }

    fn times(c: &Connection, hash: &TokenHash) -> Option<(i64, i64)> {
        c.query_row(
            "SELECT last_seen_at, expires_at FROM sessions WHERE token_hash = ?1",
            [&hash[..]],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .unwrap()
    }

    #[test]
    fn tokens_are_random_url_safe_and_round_trip_to_their_hash() {
        let a = generate_token().unwrap();
        let b = generate_token().unwrap();
        assert_ne!(a.value, b.value);
        assert_eq!(a.value.len(), 43);
        assert!(
            a.value
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_'),
            "{}",
            a.value
        );
        assert_eq!(hash_cookie_value(&a.value), Some(a.hash));
        assert_ne!(hash_cookie_value(&a.value), hash_cookie_value(&b.value));
    }

    #[test]
    fn malformed_cookie_values_are_rejected() {
        let good = generate_token().unwrap().value;
        let standard_alphabet = "+".repeat(43);
        let too_long = format!("{good}A");
        let padded = format!("{}=", &good[..42]);
        let non_ascii = "é".repeat(22); // 44 bytes
        for bad in [
            "",
            "abc",
            &"!".repeat(43),
            standard_alphabet.as_str(),
            too_long.as_str(),
            padded.as_str(),
            non_ascii.as_str(),
        ] {
            assert_eq!(hash_cookie_value(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn stores_only_the_hash() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let token = generate_token().unwrap();
        create(&c, user, &token.hash, NOW).unwrap();

        let raw = URL_SAFE_NO_PAD.decode(&token.value).unwrap();
        let stored: Vec<u8> = c
            .query_row("SELECT token_hash FROM sessions", [], |r| r.get(0))
            .unwrap();
        assert_eq!(stored, token.hash);
        assert_ne!(stored, raw);
        assert_eq!(stored, Sha256::digest(&raw).to_vec());
    }

    #[test]
    fn create_sets_a_thirty_day_expiry() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let token = generate_token().unwrap();
        create(&c, user, &token.hash, NOW).unwrap();
        assert_eq!(times(&c, &token.hash), Some((NOW, NOW + 30 * 24 * 3600)));
    }

    #[test]
    fn lookup_finds_the_user_and_ignores_unknown_tokens() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let hash = add_session(&c, user, NOW, NOW + 100);
        let got = lookup(&c, &hash, NOW).unwrap().unwrap();
        assert_eq!((got.id, got.email.as_str()), (user, "a@example.com"));
        assert!(lookup(&c, &[7; 32], NOW).unwrap().is_none());
    }

    #[test]
    fn expired_session_is_rejected_and_deleted() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let expired = add_session(&c, user, NOW - 1000, NOW - 1);
        let boundary = add_session(&c, user, NOW - 1000, NOW);
        let live = add_session(&c, user, NOW - 10, NOW + 1);

        assert!(lookup(&c, &expired, NOW).unwrap().is_none());
        assert_eq!(times(&c, &expired), None, "row deleted lazily");
        // expires_at == now counts as expired.
        assert!(lookup(&c, &boundary, NOW).unwrap().is_none());
        assert_eq!(times(&c, &boundary), None);
        assert!(lookup(&c, &live, NOW).unwrap().is_some());
        assert!(times(&c, &live).is_some());
    }

    #[test]
    fn refresh_only_when_idle_for_more_than_an_hour() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let expires = NOW + 1000;
        for idle in [0, 3599, 3600] {
            let hash = add_session(&c, user, NOW - idle, expires);
            assert!(lookup(&c, &hash, NOW).unwrap().is_some());
            assert_eq!(
                times(&c, &hash),
                Some((NOW - idle, expires)),
                "idle {idle}s must not write"
            );
        }
        let hash = add_session(&c, user, NOW - 3601, expires);
        assert!(lookup(&c, &hash, NOW).unwrap().is_some());
        assert_eq!(times(&c, &hash), Some((NOW, NOW + TTL_SECS)));
    }

    #[test]
    fn delete_removes_one_session() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        let a = add_session(&c, user, NOW, NOW + 100);
        let b = add_session(&c, user, NOW, NOW + 100);
        delete(&c, &a).unwrap();
        assert!(lookup(&c, &a, NOW).unwrap().is_none());
        assert!(lookup(&c, &b, NOW).unwrap().is_some());
        // Deleting what is not there is fine.
        delete(&c, &a).unwrap();
    }

    #[test]
    fn delete_for_user_and_cascade() {
        let c = conn();
        let alice = add_user(&c, "a@example.com");
        let bob = add_user(&c, "b@example.com");
        add_session(&c, alice, NOW, NOW + 100);
        add_session(&c, alice, NOW, NOW + 100);
        let bobs = add_session(&c, bob, NOW, NOW + 100);

        assert_eq!(delete_for_user(&c, alice).unwrap(), 2);
        assert!(times(&c, &bobs).is_some());

        c.execute("DELETE FROM users WHERE id = ?1", [bob]).unwrap();
        assert_eq!(times(&c, &bobs), None, "sessions go with their user");
    }

    #[test]
    fn purge_expired_keeps_live_sessions() {
        let c = conn();
        let user = add_user(&c, "a@example.com");
        add_session(&c, user, NOW - 100, NOW - 1);
        add_session(&c, user, NOW - 100, NOW);
        let live = add_session(&c, user, NOW - 100, NOW + 1);
        assert_eq!(purge_expired(&c, NOW).unwrap(), 2);
        assert!(times(&c, &live).is_some());
        assert_eq!(purge_expired(&c, NOW).unwrap(), 0);
    }

    #[tokio::test]
    async fn purge_once_deletes_expired_rows_through_the_pool() {
        let app = crate::test_util::test_app().await;
        db::with_conn(&app.state.db, |c| {
            let user = add_user(c, "a@example.com");
            add_session(c, user, 0, 1);
            add_session(c, user, 0, i64::MAX);
            Ok::<_, rusqlite::Error>(())
        })
        .await
        .unwrap();
        assert_eq!(purge_once(&app.state.db).await.unwrap(), 1);
        assert_eq!(purge_once(&app.state.db).await.unwrap(), 0);
    }
}
