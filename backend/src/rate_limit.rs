//! In-memory login rate limit, keyed by client IP.

use std::{
    collections::{HashMap, VecDeque},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::Arc,
    time::{Duration, Instant},
};

use axum::{
    extract::{ConnectInfo, FromRequestParts},
    http::{HeaderMap, request::Parts},
};

const MAX_ATTEMPTS: usize = 5;
const WINDOW: Duration = Duration::from_secs(15 * 60);
/// Hard cap on tracked IPs, so a flood of source addresses cannot grow the map without bound.
const MAX_KEYS: usize = 10_000;

/// Source of monotonic time, replaced by a manual clock in tests.
pub trait Clock: Send + Sync {
    fn now(&self) -> Instant;
}

pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> Instant {
        Instant::now()
    }
}

/// Sliding-window limiter: at most `max_attempts` attempts per key within `window`.
///
/// Callers `try_acquire` BEFORE checking the password and `clear` on success. Counting the
/// attempt up front means concurrent guesses cannot all slip past a check made earlier, and
/// a successful login still leaves no trace.
pub struct LoginLimiter {
    clock: Arc<dyn Clock>,
    max_attempts: usize,
    window: Duration,
    max_keys: usize,
    /// Attempt times per key, oldest first. Never longer than `max_attempts`.
    attempts: HashMap<IpAddr, VecDeque<Instant>>,
}

impl LoginLimiter {
    /// 5 attempts per 15 minutes per IP.
    pub fn new(clock: Arc<dyn Clock>) -> Self {
        Self::with_limits(clock, MAX_ATTEMPTS, WINDOW, MAX_KEYS)
    }

    pub fn with_limits(
        clock: Arc<dyn Clock>,
        max_attempts: usize,
        window: Duration,
        max_keys: usize,
    ) -> Self {
        assert!(max_attempts > 0 && max_keys > 0, "limits must be positive");
        Self {
            clock,
            max_attempts,
            window,
            max_keys,
            attempts: HashMap::new(),
        }
    }

    /// Records an attempt, or returns how long until one is allowed again.
    pub fn try_acquire(&mut self, key: IpAddr) -> Result<(), Duration> {
        let now = self.clock.now();
        let window = self.window;
        if let Some(times) = self.attempts.get_mut(&key) {
            while times
                .front()
                .is_some_and(|t| now.duration_since(*t) >= window)
            {
                times.pop_front();
            }
            if times.len() >= self.max_attempts {
                let oldest = *times.front().expect("max_attempts is at least 1");
                return Err(window.saturating_sub(now.duration_since(oldest)));
            }
            times.push_back(now);
            return Ok(());
        }
        if self.attempts.len() >= self.max_keys {
            self.evict(now);
        }
        self.attempts.insert(key, VecDeque::from([now]));
        Ok(())
    }

    /// Forgets every attempt from `key`.
    pub fn clear(&mut self, key: IpAddr) {
        self.attempts.remove(&key);
    }

    /// Makes room for one more key: drops expired entries, then the least recently active one.
    fn evict(&mut self, now: Instant) {
        let window = self.window;
        self.attempts.retain(|_, times| {
            times
                .back()
                .is_some_and(|t| now.duration_since(*t) < window)
        });
        if self.attempts.len() >= self.max_keys {
            let stalest = self
                .attempts
                .iter()
                .min_by_key(|(_, times)| times.back().copied())
                .map(|(key, _)| *key);
            if let Some(key) = stalest {
                self.attempts.remove(&key);
            }
        }
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.attempts.len()
    }
}

/// Whole seconds for a `Retry-After` header: rounded up, never 0.
pub fn retry_after_secs(wait: Duration) -> u64 {
    wait.as_secs()
        .saturating_add(u64::from(wait.subsec_nanos() > 0))
        .max(1)
}

/// Key used when no peer address is available (tests drive the router without a socket).
const NO_PEER: IpAddr = IpAddr::V4(Ipv4Addr::UNSPECIFIED);

/// The caller's IP, as a rate limit key: the rightmost `X-Forwarded-For` entry, else the TCP
/// peer.
///
/// Rightmost, because the app listens on 127.0.0.1 and only Caddy can reach it; Caddy appends
/// the real peer address, so everything to its left is client-supplied and untrusted. If the
/// app were ever exposed directly this would be spoofable, so keep it bound to loopback.
///
/// The address is normalized by `limit_key`, so one host cannot get fresh limits by changing
/// the low bits of its IPv6 address or by writing its IPv4 address in mapped form.
pub struct ClientIp(pub IpAddr);

impl ClientIp {
    fn resolve(headers: &HeaderMap, peer: Option<SocketAddr>) -> IpAddr {
        headers
            .get_all("x-forwarded-for")
            .iter()
            .next_back()
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.rsplit(',').next())
            .and_then(|v| v.trim().parse().ok())
            .or(peer.map(|p| p.ip()))
            .map_or(NO_PEER, limit_key)
    }
}

/// IPv4-mapped IPv6 (`::ffff:a.b.c.d`) becomes the plain IPv4 address. Any other IPv6 address
/// is reduced to its /64, the smallest block an ISP routes to one subscriber, so the 2^64
/// addresses inside it share one limit. IPv4 is unchanged.
fn limit_key(ip: IpAddr) -> IpAddr {
    match ip {
        IpAddr::V4(_) => ip,
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => IpAddr::V4(v4),
            None => IpAddr::V6(Ipv6Addr::from(u128::from(v6) & (u128::MAX << 64))),
        },
    }
}

impl<S: Send + Sync> FromRequestParts<S> for ClientIp {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Self::Rejection> {
        let peer = parts
            .extensions
            .get::<ConnectInfo<SocketAddr>>()
            .map(|c| c.0);
        Ok(Self(Self::resolve(&parts.headers, peer)))
    }
}

/// Manual clock for deterministic tests.
#[cfg(test)]
pub struct ManualClock {
    base: Instant,
    offset: std::sync::Mutex<Duration>,
}

#[cfg(test)]
impl ManualClock {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            base: Instant::now(),
            offset: std::sync::Mutex::new(Duration::ZERO),
        })
    }

    pub fn advance(&self, by: Duration) {
        *self.offset.lock().unwrap() += by;
    }
}

#[cfg(test)]
impl Clock for ManualClock {
    fn now(&self) -> Instant {
        self.base + *self.offset.lock().unwrap()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(n: u8) -> IpAddr {
        IpAddr::V4(Ipv4Addr::new(10, 0, 0, n))
    }

    fn secs(n: u64) -> Duration {
        Duration::from_secs(n)
    }

    fn limiter(clock: &Arc<ManualClock>) -> LoginLimiter {
        LoginLimiter::new(clock.clone())
    }

    #[test]
    fn sixth_attempt_in_the_window_is_refused() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..5 {
            assert!(l.try_acquire(ip(1)).is_ok());
            clock.advance(secs(1));
        }
        // First attempt was 5s ago: 15 min window leaves 895s.
        assert_eq!(l.try_acquire(ip(1)), Err(secs(895)));
        // Refused attempts are not recorded: the wait does not grow.
        clock.advance(secs(10));
        assert_eq!(l.try_acquire(ip(1)), Err(secs(885)));
    }

    #[test]
    fn window_slides() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..5 {
            l.try_acquire(ip(1)).unwrap();
            clock.advance(secs(60));
        }
        // t = 300s. Window is 900s: the first attempt (t=0) expires at t=900 exactly.
        clock.advance(secs(599));
        assert_eq!(l.try_acquire(ip(1)), Err(secs(1)));
        clock.advance(secs(1));
        assert!(
            l.try_acquire(ip(1)).is_ok(),
            "oldest attempt left the window"
        );
        // That freed exactly one slot; the next oldest expires 60s later.
        assert_eq!(l.try_acquire(ip(1)), Err(secs(60)));
    }

    #[test]
    fn fully_resets_after_the_window() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..5 {
            l.try_acquire(ip(1)).unwrap();
        }
        assert!(l.try_acquire(ip(1)).is_err());
        clock.advance(WINDOW);
        for _ in 0..5 {
            assert!(l.try_acquire(ip(1)).is_ok());
        }
        assert!(l.try_acquire(ip(1)).is_err());
    }

    #[test]
    fn clear_resets_one_key_only() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..5 {
            l.try_acquire(ip(1)).unwrap();
            l.try_acquire(ip(2)).unwrap();
        }
        l.clear(ip(1));
        assert!(l.try_acquire(ip(1)).is_ok());
        assert!(l.try_acquire(ip(2)).is_err());
    }

    #[test]
    fn keys_are_independent() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..5 {
            l.try_acquire(ip(1)).unwrap();
        }
        assert!(l.try_acquire(ip(1)).is_err());
        assert!(l.try_acquire(ip(2)).is_ok());
    }

    #[test]
    fn memory_is_bounded_and_expired_entries_go_first() {
        let clock = ManualClock::new();
        let mut l = LoginLimiter::with_limits(clock.clone(), 5, WINDOW, 3);
        l.try_acquire(ip(1)).unwrap();
        clock.advance(secs(10));
        l.try_acquire(ip(2)).unwrap();
        clock.advance(secs(10));
        l.try_acquire(ip(3)).unwrap();
        assert_eq!(l.len(), 3);

        // Full of live entries: the least recently active one (ip 1) is evicted.
        clock.advance(secs(10));
        l.try_acquire(ip(4)).unwrap();
        assert_eq!(l.len(), 3);
        assert!(!l.attempts.contains_key(&ip(1)));
        assert!(l.attempts.contains_key(&ip(2)));

        // Once everything has expired, a new key sweeps them all.
        clock.advance(WINDOW);
        l.try_acquire(ip(5)).unwrap();
        assert_eq!(l.len(), 1);
    }

    #[test]
    fn per_key_history_never_exceeds_the_limit() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        for _ in 0..100 {
            let _ = l.try_acquire(ip(1));
        }
        assert_eq!(l.attempts[&ip(1)].len(), MAX_ATTEMPTS);
    }

    #[test]
    fn retry_after_rounds_up_and_is_never_zero() {
        assert_eq!(retry_after_secs(secs(30)), 30);
        assert_eq!(retry_after_secs(Duration::from_millis(30_001)), 31);
        assert_eq!(retry_after_secs(Duration::from_millis(1)), 1);
        assert_eq!(retry_after_secs(Duration::ZERO), 1);
    }

    #[test]
    fn client_ip_prefers_rightmost_forwarded_entry() {
        let peer: SocketAddr = "127.0.0.1:5000".parse().unwrap();
        let resolve = |xff: &[&str], peer| {
            let mut h = HeaderMap::new();
            for v in xff {
                h.append("x-forwarded-for", v.parse().unwrap());
            }
            ClientIp::resolve(&h, peer)
        };
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();

        assert_eq!(resolve(&["203.0.113.9"], Some(peer)), ip("203.0.113.9"));
        // Client-supplied entries on the left are ignored.
        assert_eq!(
            resolve(&["1.1.1.1, 2.2.2.2,  203.0.113.9"], Some(peer)),
            ip("203.0.113.9")
        );
        // Repeated header lines: the last line, last entry.
        assert_eq!(
            resolve(&["1.1.1.1, 2.2.2.2", "203.0.113.9"], Some(peer)),
            ip("203.0.113.9")
        );
        assert_eq!(resolve(&["2001:db8::1"], None), ip("2001:db8::"));
        // No header, or an unusable one: the TCP peer.
        assert_eq!(resolve(&[], Some(peer)), ip("127.0.0.1"));
        assert_eq!(resolve(&["garbage"], Some(peer)), ip("127.0.0.1"));
        // Neither: a fixed fallback key.
        assert_eq!(resolve(&[], None), NO_PEER);
    }

    #[test]
    fn ipv6_addresses_in_one_64_share_a_key() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        let key = |s: &str| limit_key(ip(s));

        assert_eq!(key("2001:db8:1:2::1"), ip("2001:db8:1:2::"));
        assert_eq!(
            key("2001:db8:1:2::1"),
            key("2001:db8:1:2:ffff:ffff:ffff:ffff")
        );
        assert_eq!(key("2001:db8:1:2::1"), key("2001:db8:1:2:dead:beef::9"));
        // A different /64 is a different key, including the neighbours either side.
        assert_ne!(key("2001:db8:1:2::1"), key("2001:db8:1:3::1"));
        assert_ne!(
            key("2001:db8:1:2::1"),
            key("2001:db8:1:1:ffff:ffff:ffff:ffff")
        );
        assert_ne!(key("2001:db8:1:2::1"), key("2001:db8:2:2::1"));
        // Nothing special-cased: the loopback address masks like any other.
        assert_eq!(key("::1"), ip("::"));
    }

    #[test]
    fn ipv4_mapped_ipv6_is_the_plain_ipv4_address() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        assert_eq!(limit_key(ip("::ffff:203.0.113.9")), ip("203.0.113.9"));
        assert_eq!(limit_key(ip("::ffff:cb00:7109")), ip("203.0.113.9"));
        assert_eq!(limit_key(ip("203.0.113.9")), ip("203.0.113.9"));
        // Only the mapped range collapses: a nearby IPv6 address is not an IPv4 address.
        assert!(limit_key(ip("::fffe:203.0.113.9")).is_ipv6());
    }

    #[test]
    fn client_ip_applies_the_key_to_forwarded_and_peer_addresses() {
        let ip = |s: &str| s.parse::<IpAddr>().unwrap();
        let forwarded = |value: &str, peer: Option<SocketAddr>| {
            let mut h = HeaderMap::new();
            h.append("x-forwarded-for", value.parse().unwrap());
            ClientIp::resolve(&h, peer)
        };
        assert_eq!(forwarded("2001:db8:1:2::77", None), ip("2001:db8:1:2::"));
        assert_eq!(forwarded("::ffff:203.0.113.9", None), ip("203.0.113.9"));
        // The TCP peer is normalized the same way: dual-stack sockets report mapped IPv4.
        let mapped: SocketAddr = "[::ffff:203.0.113.9]:4000".parse().unwrap();
        assert_eq!(forwarded("garbage", Some(mapped)), ip("203.0.113.9"));
        let v6: SocketAddr = "[2001:db8:1:2::5]:4000".parse().unwrap();
        assert_eq!(forwarded("garbage", Some(v6)), ip("2001:db8:1:2::"));
    }

    #[test]
    fn one_ipv6_64_shares_one_limit_and_another_does_not() {
        let clock = ManualClock::new();
        let mut l = limiter(&clock);
        let key = |s: &str| limit_key(s.parse().unwrap());
        for i in 0..5u16 {
            // Five different addresses in one /64: all count against the same key.
            assert!(l.try_acquire(key(&format!("2001:db8:1:2::{i:x}"))).is_ok());
        }
        assert!(l.try_acquire(key("2001:db8:1:2:aaaa::1")).is_err());
        assert!(l.try_acquire(key("2001:db8:1:3::1")).is_ok());

        // A mapped IPv4 address shares the limit of the plain one.
        for _ in 0..5 {
            assert!(l.try_acquire(key("::ffff:198.51.100.7")).is_ok());
        }
        assert!(l.try_acquire(key("198.51.100.7")).is_err());
    }
}
