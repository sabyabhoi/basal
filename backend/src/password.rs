//! Password policy and Argon2id hashing. Hashing and verifying cost ~19 MiB and tens of
//! milliseconds, so both run on the blocking pool, never on the async runtime, and at most
//! `MAX_CONCURRENT_HASHES` run at once, so a burst of logins cannot exhaust memory.

use argon2::{
    Argon2,
    password_hash::{Error as PhError, PasswordHasher, PasswordVerifier, phc::PasswordHash},
};
use std::sync::{Arc, LazyLock};

use tokio::sync::Semaphore;

pub const MIN_PASSWORD_CHARS: usize = 12;
/// Upper bound so an attacker cannot make us hash megabytes of input.
pub const MAX_PASSWORD_CHARS: usize = 128;

/// Argon2id v19, m = 19 MiB, t = 2, p = 1 (the `argon2` crate default, OWASP's second option).
/// Pinned by a test so a crate upgrade cannot silently change it.
fn hasher() -> Argon2<'static> {
    Argon2::default()
}

/// Hash of a throwaway password with the same parameters as `hasher()`. Login verifies against
/// it when the email is unknown, so both paths cost about the same.
pub const DUMMY_HASH: &str = "$argon2id$v=19$m=19456,t=2,p=1$ZHVtbXlzYWx0ZHVtbXlzYQ$zFgBGVeFppCwIurK7O99pNXV0msIGCZUhWz+gyFB2xU";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum PolicyError {
    #[error("password must be at least {MIN_PASSWORD_CHARS} characters")]
    TooShort,
    #[error("password must be at most {MAX_PASSWORD_CHARS} characters")]
    TooLong,
}

/// An internal failure (RNG, allocation, corrupt stored hash), never a wrong password.
#[derive(Debug, thiserror::Error)]
#[error("password hashing: {0}")]
pub struct HashError(String);

pub fn validate(password: &str) -> Result<(), PolicyError> {
    // Counting stops one past the maximum, so a huge input costs little.
    match password.chars().take(MAX_PASSWORD_CHARS + 1).count() {
        n if n < MIN_PASSWORD_CHARS => Err(PolicyError::TooShort),
        n if n > MAX_PASSWORD_CHARS => Err(PolicyError::TooLong),
        _ => Ok(()),
    }
}

/// The only check login makes: longer than any stored password can be, so skip hashing.
pub fn exceeds_max(password: &str) -> bool {
    password.chars().nth(MAX_PASSWORD_CHARS).is_some()
}

/// Process-wide cap on Argon2 jobs: 2 x 19 MiB at a time, however many requests arrive. The
/// rest wait on the semaphore, which costs a queue slot, not a thread or 19 MiB.
const MAX_CONCURRENT_HASHES: usize = 2;
static ARGON2_PERMITS: LazyLock<Arc<Semaphore>> =
    LazyLock::new(|| Arc::new(Semaphore::new(MAX_CONCURRENT_HASHES)));

/// Runs `work` on the blocking pool once `limit` has a free permit. The permit moves into the
/// blocking closure, so it is held until the work really finishes, even if the caller is
/// dropped meanwhile (a client that disconnects mid-login cannot make the slot look free
/// while its 19 MiB are still in use).
async fn run_limited<T: Send + 'static>(
    limit: Arc<Semaphore>,
    work: impl FnOnce() -> Result<T, HashError> + Send + 'static,
) -> Result<T, HashError> {
    let permit = limit
        .acquire_owned()
        .await
        .map_err(|e| HashError(e.to_string()))?;
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        work()
    })
    .await
    .map_err(|e| HashError(e.to_string()))?
}

/// Returns a PHC string with a fresh random salt. Does not check the policy.
pub async fn hash(password: String) -> Result<String, HashError> {
    run_limited(ARGON2_PERMITS.clone(), move || {
        hasher()
            .hash_password(password.as_bytes())
            .map(|h| h.to_string())
            .map_err(|e| HashError(e.to_string()))
    })
    .await
}

/// `Ok(false)` for a wrong password. The parameters come from the stored PHC string.
pub async fn verify(password: String, phc: String) -> Result<bool, HashError> {
    run_limited(ARGON2_PERMITS.clone(), move || {
        let parsed = PasswordHash::new(&phc).map_err(|e| HashError(e.to_string()))?;
        match hasher().verify_password(password.as_bytes(), &parsed) {
            Ok(()) => Ok(true),
            Err(PhError::PasswordInvalid) => Ok(false),
            Err(e) => Err(HashError(e.to_string())),
        }
    })
    .await
}

#[cfg(test)]
mod tests {
    use argon2::Params;

    use std::{
        sync::{
            Condvar, Mutex,
            atomic::{AtomicUsize, Ordering},
        },
        time::Duration,
    };

    use tokio::sync::mpsc;

    use super::*;

    #[test]
    fn policy_bounds_are_in_characters() {
        assert_eq!(validate(&"a".repeat(11)), Err(PolicyError::TooShort));
        assert_eq!(validate(&"a".repeat(12)), Ok(()));
        assert_eq!(validate(&"a".repeat(128)), Ok(()));
        assert_eq!(validate(&"a".repeat(129)), Err(PolicyError::TooLong));
        // 12 characters, 48 bytes.
        assert_eq!(validate(&"🔑".repeat(12)), Ok(()));
        assert_eq!(validate(&"🔑".repeat(11)), Err(PolicyError::TooShort));
        assert_eq!(validate(&"🔑".repeat(129)), Err(PolicyError::TooLong));
    }

    #[test]
    fn exceeds_max_matches_policy() {
        assert!(!exceeds_max(&"a".repeat(128)));
        assert!(exceeds_max(&"a".repeat(129)));
        assert!(!exceeds_max(""));
    }

    #[tokio::test]
    async fn hash_verify_round_trip() {
        let hash = hash("correct horse battery".into()).await.unwrap();
        assert!(
            hash.starts_with("$argon2id$v=19$m=19456,t=2,p=1$"),
            "{hash}"
        );
        assert!(
            verify("correct horse battery".into(), hash.clone())
                .await
                .unwrap()
        );
        assert!(!verify("wrong horse battery".into(), hash).await.unwrap());
    }

    #[tokio::test]
    async fn salts_differ() {
        let a = hash("correct horse battery".into()).await.unwrap();
        let b = hash("correct horse battery".into()).await.unwrap();
        assert_ne!(a, b);
    }

    #[tokio::test]
    async fn corrupt_stored_hash_is_an_error_not_a_mismatch() {
        assert!(verify("x".into(), "not a phc string".into()).await.is_err());
    }

    /// Blocks workers on a std thread until `open`.
    struct Gate {
        open: Mutex<bool>,
        changed: Condvar,
    }

    impl Gate {
        fn new() -> Arc<Self> {
            Arc::new(Self {
                open: Mutex::new(false),
                changed: Condvar::new(),
            })
        }

        fn wait(&self) {
            let mut open = self.open.lock().unwrap();
            while !*open {
                open = self.changed.wait(open).unwrap();
            }
        }

        fn open(&self) {
            *self.open.lock().unwrap() = true;
            self.changed.notify_all();
        }
    }

    fn semaphore(permits: usize) -> Arc<Semaphore> {
        Arc::new(Semaphore::new(permits))
    }

    /// A limited job that reports when it starts, tracks how many run at once, and then waits
    /// at the gate.
    fn gated_job(
        limit: &Arc<Semaphore>,
        gate: &Arc<Gate>,
        running: &Arc<AtomicUsize>,
        peak: &Arc<AtomicUsize>,
        started: &mpsc::UnboundedSender<()>,
    ) -> tokio::task::JoinHandle<Result<(), HashError>> {
        let (gate, running, peak, started) =
            (gate.clone(), running.clone(), peak.clone(), started.clone());
        tokio::spawn(run_limited(limit.clone(), move || {
            let now = running.fetch_add(1, Ordering::SeqCst) + 1;
            peak.fetch_max(now, Ordering::SeqCst);
            started.send(()).unwrap();
            gate.wait();
            running.fetch_sub(1, Ordering::SeqCst);
            Ok(())
        }))
    }

    #[tokio::test]
    async fn at_most_the_permit_count_of_jobs_run_at_once() {
        let limit = semaphore(2);
        let (gate, running, peak) = (Gate::new(), Arc::default(), Arc::default());
        let (started_tx, mut started_rx) = mpsc::unbounded_channel();

        let jobs: Vec<_> = (0..6)
            .map(|_| gated_job(&limit, &gate, &running, &peak, &started_tx))
            .collect();

        // Two jobs get in and sit at the gate. The other four have no permit to take.
        started_rx.recv().await.unwrap();
        started_rx.recv().await.unwrap();
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert_eq!(limit.available_permits(), 0);
        assert_eq!(
            running.load(Ordering::SeqCst),
            2,
            "a third job got past the cap"
        );

        gate.open();
        for job in jobs {
            job.await.unwrap().unwrap();
        }
        assert_eq!(
            peak.load(Ordering::SeqCst),
            2,
            "never more than 2 at once, 2 reached"
        );
        assert_eq!(limit.available_permits(), 2, "every permit came back");
    }

    #[tokio::test]
    async fn permit_is_held_until_the_work_ends_even_if_the_caller_is_dropped() {
        let limit = semaphore(1);
        let (gate, running, peak) = (Gate::new(), Arc::default(), Arc::default());
        let (started_tx, mut started_rx) = mpsc::unbounded_channel();

        // A client that disconnects mid-login drops the request future.
        let job = gated_job(&limit, &gate, &running, &peak, &started_tx);
        started_rx.recv().await.unwrap();
        job.abort();
        assert!(job.await.unwrap_err().is_cancelled());
        assert_eq!(
            running.load(Ordering::SeqCst),
            1,
            "the blocking work carries on"
        );
        assert_eq!(limit.available_permits(), 0, "so it still holds its permit");

        gate.open();
        for _ in 0..500 {
            if limit.available_permits() == 1 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(
            limit.available_permits(),
            1,
            "released once the work finished"
        );
    }

    #[tokio::test]
    async fn hash_and_verify_share_the_process_wide_cap() {
        let held = ARGON2_PERMITS
            .clone()
            .acquire_many_owned(MAX_CONCURRENT_HASHES as u32)
            .await
            .unwrap();
        let wait = Duration::from_millis(100);
        let phc = DUMMY_HASH.to_string();
        assert!(
            tokio::time::timeout(wait, hash("correct horse battery".into()))
                .await
                .is_err(),
            "hash ran without a permit"
        );
        assert!(
            tokio::time::timeout(wait, verify("correct horse battery".into(), phc))
                .await
                .is_err(),
            "verify ran without a permit"
        );
        drop(held);
        assert!(hash("correct horse battery".into()).await.is_ok());
    }

    #[tokio::test]
    async fn dummy_hash_is_valid_and_matches_the_real_parameters() {
        let parsed = PasswordHash::new(DUMMY_HASH).unwrap();
        let params = Params::try_from(&parsed).unwrap();
        let real = Params::default();
        assert_eq!(
            (params.m_cost(), params.t_cost(), params.p_cost()),
            (real.m_cost(), real.t_cost(), real.p_cost())
        );
        assert_eq!(real.m_cost(), 19 * 1024);
        assert_eq!((real.t_cost(), real.p_cost()), (2, 1));
        assert!(
            !verify("anything at all".into(), DUMMY_HASH.into())
                .await
                .unwrap()
        );
    }
}
