//! Users: email normalization and the create / set-password operations the CLI uses.
//! There is no signup endpoint; accounts exist only because an operator ran the CLI.

use deadpool_sqlite::Pool;
use rusqlite::{OptionalExtension, TransactionBehavior, ffi};
use serde::Serialize;

use crate::{
    db::{self, DbError},
    password::{self, HashError, PolicyError},
    session,
};

/// RFC 5321 limit for an address.
const MAX_EMAIL_BYTES: usize = 254;

#[derive(Debug, Serialize)]
pub struct User {
    pub id: i64,
    pub email: String,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum EmailError {
    #[error("email must contain exactly one '@'")]
    NotOneAt,
    #[error("email has an empty local part or domain")]
    Empty,
    #[error("email is longer than {MAX_EMAIL_BYTES} bytes")]
    TooLong,
}

#[derive(Debug, thiserror::Error)]
pub enum UserError {
    #[error(transparent)]
    Email(#[from] EmailError),
    #[error(transparent)]
    Password(#[from] PolicyError),
    #[error("a user with email {0} already exists")]
    EmailTaken(String),
    #[error("no user with email {0}")]
    NotFound(String),
    #[error(transparent)]
    Hash(#[from] HashError),
    #[error(transparent)]
    Db(#[from] DbError),
}

/// Trims and lowercases, then checks the shape: one `@`, text on both sides, at most 254 bytes.
/// Deliverability is not checked; this only keeps junk out of the unique index.
pub fn normalize_email(raw: &str) -> Result<String, EmailError> {
    let email = raw.trim().to_lowercase();
    if email.len() > MAX_EMAIL_BYTES {
        return Err(EmailError::TooLong);
    }
    let mut parts = email.split('@');
    match (parts.next(), parts.next(), parts.next()) {
        (Some(local), Some(domain), None) => {
            if local.is_empty() || domain.is_empty() {
                Err(EmailError::Empty)
            } else {
                Ok(email)
            }
        }
        _ => Err(EmailError::NotOneAt),
    }
}

/// What login needs to check a password.
pub struct Credentials {
    pub id: i64,
    pub email: String,
    pub password_hash: String,
}

/// `email` must already be normalized.
pub fn find_credentials(
    conn: &rusqlite::Connection,
    email: &str,
) -> rusqlite::Result<Option<Credentials>> {
    conn.query_row(
        "SELECT id, email, password_hash FROM users WHERE email = ?1",
        [email],
        |r| {
            Ok(Credentials {
                id: r.get(0)?,
                email: r.get(1)?,
                password_hash: r.get(2)?,
            })
        },
    )
    .optional()
}

/// Whether a user with this (raw) email exists.
pub async fn exists(pool: &Pool, email: &str) -> Result<bool, UserError> {
    let email = normalize_email(email)?;
    let found = db::with_conn(pool, move |c| find_credentials(c, &email)).await?;
    Ok(found.is_some())
}

/// Creates a user. Fails if the email is malformed, the password breaks the policy, or the
/// email is taken.
pub async fn create(pool: &Pool, email: &str, password: &str) -> Result<User, UserError> {
    let email = normalize_email(email)?;
    password::validate(password)?;
    let password_hash = password::hash(password.to_owned()).await?;
    let created_at = session::unix_now();

    let taken = email.clone();
    let inserted = db::with_conn(pool, move |c| {
        let res = c.execute(
            "INSERT INTO users (email, password_hash, created_at) VALUES (?1, ?2, ?3)",
            rusqlite::params![email, password_hash, created_at],
        );
        match res {
            Ok(_) => Ok(Some(User {
                id: c.last_insert_rowid(),
                email,
            })),
            Err(e) if is_unique_violation(&e) => Ok(None),
            Err(e) => Err(e),
        }
    })
    .await?;
    inserted.ok_or(UserError::EmailTaken(taken))
}

/// Replaces the password and deletes every session of the user, so anyone logged in with the
/// old password is logged out. Returns how many sessions were revoked.
pub async fn set_password(pool: &Pool, email: &str, password: &str) -> Result<usize, UserError> {
    let email = normalize_email(email)?;
    password::validate(password)?;
    let password_hash = password::hash(password.to_owned()).await?;

    let missing = email.clone();
    let revoked = db::with_conn(pool, move |c| {
        let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let id = tx
            .query_row("SELECT id FROM users WHERE email = ?1", [&email], |r| {
                r.get::<_, i64>(0)
            })
            .optional()?;
        let Some(id) = id else {
            return Ok(None);
        };
        tx.execute(
            "UPDATE users SET password_hash = ?1 WHERE id = ?2",
            rusqlite::params![password_hash, id],
        )?;
        let revoked = session::delete_for_user(&tx, id)?;
        tx.commit()?;
        Ok::<_, rusqlite::Error>(Some(revoked))
    })
    .await?;
    revoked.ok_or(UserError::NotFound(missing))
}

fn is_unique_violation(e: &rusqlite::Error) -> bool {
    matches!(
        e,
        rusqlite::Error::SqliteFailure(f, _) if f.extended_code == ffi::SQLITE_CONSTRAINT_UNIQUE
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_util::test_app;

    const PW: &str = "correct horse battery";

    #[test]
    fn email_is_trimmed_and_lowercased() {
        assert_eq!(
            normalize_email("  Me@Example.COM \n").unwrap(),
            "me@example.com"
        );
    }

    #[test]
    fn email_shape_is_checked() {
        assert_eq!(normalize_email(""), Err(EmailError::NotOneAt));
        assert_eq!(normalize_email("no-at-sign"), Err(EmailError::NotOneAt));
        assert_eq!(normalize_email("a@b@c"), Err(EmailError::NotOneAt));
        assert_eq!(normalize_email("@example.com"), Err(EmailError::Empty));
        assert_eq!(normalize_email("me@"), Err(EmailError::Empty));
        assert_eq!(normalize_email("@"), Err(EmailError::Empty));
        assert_eq!(normalize_email("   "), Err(EmailError::NotOneAt));
    }

    #[test]
    fn email_length_limit_is_254_bytes() {
        let at = |n: usize| format!("{}@example.com", "a".repeat(n - "@example.com".len()));
        assert!(normalize_email(&at(254)).is_ok());
        assert_eq!(normalize_email(&at(255)), Err(EmailError::TooLong));
    }

    #[tokio::test]
    async fn create_stores_a_normalized_email_and_an_argon2_hash() {
        let app = test_app().await;
        let user = create(&app.state.db, "  Me@Example.COM ", PW)
            .await
            .unwrap();
        assert_eq!(user.email, "me@example.com");

        let (email, hash) = db::with_conn(&app.state.db, |c| {
            c.query_row("SELECT email, password_hash FROM users", [], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
        })
        .await
        .unwrap();
        assert_eq!(email, "me@example.com");
        assert!(hash.starts_with("$argon2id$"));
        assert!(!hash.contains(PW));
        assert!(password::verify(PW.into(), hash).await.unwrap());
    }

    #[tokio::test]
    async fn duplicate_email_is_rejected_whatever_the_case() {
        let app = test_app().await;
        create(&app.state.db, "me@example.com", PW).await.unwrap();
        let err = create(&app.state.db, " ME@example.com ", PW)
            .await
            .unwrap_err();
        assert!(
            matches!(&err, UserError::EmailTaken(e) if e == "me@example.com"),
            "{err}"
        );
        assert_eq!(
            err.to_string(),
            "a user with email me@example.com already exists"
        );
    }

    #[tokio::test]
    async fn create_rejects_bad_input_and_stores_nothing() {
        let app = test_app().await;
        let err = create(&app.state.db, "me@example.com", "short")
            .await
            .unwrap_err();
        assert!(matches!(err, UserError::Password(PolicyError::TooShort)));
        let err = create(&app.state.db, "me@example.com", &"x".repeat(129))
            .await
            .unwrap_err();
        assert!(matches!(err, UserError::Password(PolicyError::TooLong)));
        let err = create(&app.state.db, "nope", PW).await.unwrap_err();
        assert!(matches!(err, UserError::Email(EmailError::NotOneAt)));

        let n = db::with_conn(&app.state.db, |c| {
            c.query_row("SELECT COUNT(*) FROM users", [], |r| r.get::<_, i64>(0))
        })
        .await
        .unwrap();
        assert_eq!(n, 0);
    }

    #[tokio::test]
    async fn set_password_changes_the_hash_and_revokes_only_that_users_sessions() {
        let app = test_app().await;
        let alice = create(&app.state.db, "alice@example.com", PW)
            .await
            .unwrap();
        let bob = create(&app.state.db, "bob@example.com", PW).await.unwrap();
        db::with_conn(&app.state.db, move |c| {
            for (user, n) in [(alice.id, 2), (bob.id, 1)] {
                for _ in 0..n {
                    let t = session::generate_token().unwrap();
                    session::create(c, user, &t.hash, session::unix_now())?;
                }
            }
            Ok::<_, rusqlite::Error>(())
        })
        .await
        .unwrap();

        let revoked = set_password(&app.state.db, " Alice@Example.com", "a brand new password")
            .await
            .unwrap();
        assert_eq!(revoked, 2);

        let (hash, sessions) = db::with_conn(&app.state.db, |c| {
            let hash = c.query_row(
                "SELECT password_hash FROM users WHERE email = 'alice@example.com'",
                [],
                |r| r.get::<_, String>(0),
            )?;
            let sessions =
                c.query_row("SELECT COUNT(*) FROM sessions", [], |r| r.get::<_, i64>(0))?;
            Ok::<_, rusqlite::Error>((hash, sessions))
        })
        .await
        .unwrap();
        assert!(
            password::verify("a brand new password".into(), hash.clone())
                .await
                .unwrap()
        );
        assert!(!password::verify(PW.into(), hash).await.unwrap());
        assert_eq!(sessions, 1, "bob keeps his session");
    }

    #[tokio::test]
    async fn set_password_for_a_missing_user_fails() {
        let app = test_app().await;
        let err = set_password(&app.state.db, "ghost@example.com", PW)
            .await
            .unwrap_err();
        assert!(
            matches!(&err, UserError::NotFound(e) if e == "ghost@example.com"),
            "{err}"
        );
        assert_eq!(err.to_string(), "no user with email ghost@example.com");
    }

    #[tokio::test]
    async fn set_password_enforces_the_policy_and_keeps_the_old_one() {
        let app = test_app().await;
        let user = create(&app.state.db, "me@example.com", PW).await.unwrap();
        let err = set_password(&app.state.db, &user.email, "short")
            .await
            .unwrap_err();
        assert!(matches!(err, UserError::Password(PolicyError::TooShort)));
        let hash = db::with_conn(&app.state.db, |c| {
            c.query_row("SELECT password_hash FROM users", [], |r| {
                r.get::<_, String>(0)
            })
        })
        .await
        .unwrap();
        assert!(password::verify(PW.into(), hash).await.unwrap());
    }

    #[tokio::test]
    async fn exists_normalizes_its_input() {
        let app = test_app().await;
        create(&app.state.db, "me@example.com", PW).await.unwrap();
        assert!(exists(&app.state.db, " ME@example.com").await.unwrap());
        assert!(!exists(&app.state.db, "other@example.com").await.unwrap());
        assert!(exists(&app.state.db, "garbage").await.is_err());
    }
}
