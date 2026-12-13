use std::{net::SocketAddr, path::PathBuf, time::Duration};

use base64::{Engine, engine::general_purpose::STANDARD};

const DEFAULT_ADDR: &str = "127.0.0.1:3310";
const DEFAULT_DATABASE_PATH: &str = "./data/basal.db";
const DEFAULT_SYNC_INTERVAL_SECS: u64 = 1800;
const MIN_SYNC_INTERVAL_SECS: u64 = 300;
const GOOGLE_VARS: [&str; 4] = [
    "GOOGLE_CLIENT_ID",
    "GOOGLE_CLIENT_SECRET",
    "PUBLIC_URL",
    "TOKEN_ENCRYPTION_KEY",
];
pub const DEFAULT_GOOGLE_AUTH_URL: &str = "https://accounts.google.com/o/oauth2/v2/auth";
pub const DEFAULT_GOOGLE_TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
pub const DEFAULT_GOOGLE_REVOKE_URL: &str = "https://oauth2.googleapis.com/revoke";
pub const DEFAULT_GOOGLE_API_BASE: &str = "https://health.googleapis.com/v4";

#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("{key}={value:?} is invalid: {reason}")]
    Invalid {
        key: &'static str,
        value: String,
        reason: String,
    },
    #[error("required environment variable {0} is not set")]
    Missing(&'static str),
    #[error(
        "set all of GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, PUBLIC_URL and TOKEN_ENCRYPTION_KEY, or none; missing: {0}"
    )]
    PartialGoogle(String),
}

/// The Google OAuth client. Present only when all four Google variables are set.
#[derive(Clone)]
pub struct GoogleConfig {
    pub client_id: String,
    pub client_secret: String,
    /// `https://host`, no trailing slash. The redirect URI is `{public_url}/api/google/callback`.
    pub public_url: String,
    pub token_key: crate::crypto::Key,
    /// Endpoint overrides for tests and the fake Google server; defaults are Google's.
    pub auth_url: String,
    pub token_url: String,
    pub revoke_url: String,
    pub api_base: String,
}

impl GoogleConfig {
    pub fn redirect_uri(&self) -> String {
        format!("{}/api/google/callback", self.public_url)
    }
}

// Hand-written so secrets never reach logs through `{:?}`.
impl std::fmt::Debug for GoogleConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("GoogleConfig")
            .field("client_id", &self.client_id)
            .field("public_url", &self.public_url)
            .finish_non_exhaustive()
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    pub addr: SocketAddr,
    pub database_path: PathBuf,
    /// Adds `Secure` to the session cookie. Turn off only for plain-http local dev.
    pub cookie_secure: bool,
    pub google: Option<GoogleConfig>,
    pub sync_interval: Duration,
}

impl Config {
    pub fn from_env() -> Result<Self, ConfigError> {
        Self::from_lookup(|key| std::env::var(key).ok())
    }

    /// Takes the variable lookup as a parameter so tests need not mutate the process environment.
    pub fn from_lookup(get: impl Fn(&str) -> Option<String>) -> Result<Self, ConfigError> {
        let addr = optional(&get, "ADDR").unwrap_or_else(|| DEFAULT_ADDR.into());
        Ok(Self {
            addr: addr
                .parse()
                .map_err(|e: std::net::AddrParseError| ConfigError::Invalid {
                    key: "ADDR",
                    value: addr.clone(),
                    reason: e.to_string(),
                })?,
            database_path: optional(&get, "DATABASE_PATH")
                .unwrap_or_else(|| DEFAULT_DATABASE_PATH.into())
                .into(),
            cookie_secure: parse_bool(&get, "COOKIE_SECURE", true)?,
            google: google(&get)?,
            sync_interval: sync_interval(&get)?,
        })
    }
}

fn google(get: &impl Fn(&str) -> Option<String>) -> Result<Option<GoogleConfig>, ConfigError> {
    let missing: Vec<&str> = GOOGLE_VARS
        .into_iter()
        .filter(|k| optional(get, k).is_none())
        .collect();
    if missing.len() == GOOGLE_VARS.len() {
        return Ok(None);
    }
    if !missing.is_empty() {
        return Err(ConfigError::PartialGoogle(missing.join(", ")));
    }
    let public_url = required(get, "PUBLIC_URL")?;
    check_public_url(&public_url).map_err(|reason| ConfigError::Invalid {
        key: "PUBLIC_URL",
        value: public_url.clone(),
        reason: reason.into(),
    })?;
    let key_b64 = required(get, "TOKEN_ENCRYPTION_KEY")?;
    let token_key = STANDARD
        .decode(key_b64.trim())
        .ok()
        .and_then(|k| <[u8; 32]>::try_from(k).ok())
        .ok_or_else(|| ConfigError::Invalid {
            key: "TOKEN_ENCRYPTION_KEY",
            value: "<redacted>".into(),
            reason: "expected base64 of exactly 32 bytes (openssl rand -base64 32)".into(),
        })?;
    let url = |key: &'static str, default: &str| -> Result<String, ConfigError> {
        let value = optional(get, key).unwrap_or_else(|| default.into());
        match reqwest::Url::parse(&value) {
            Ok(u) if matches!(u.scheme(), "http" | "https") && u.has_host() => Ok(value),
            _ => Err(ConfigError::Invalid {
                key,
                value,
                reason: "expected an http(s) URL".into(),
            }),
        }
    };
    Ok(Some(GoogleConfig {
        client_id: required(get, "GOOGLE_CLIENT_ID")?,
        client_secret: required(get, "GOOGLE_CLIENT_SECRET")?,
        public_url,
        token_key,
        auth_url: url("GOOGLE_AUTH_URL", DEFAULT_GOOGLE_AUTH_URL)?,
        token_url: url("GOOGLE_TOKEN_URL", DEFAULT_GOOGLE_TOKEN_URL)?,
        revoke_url: url("GOOGLE_REVOKE_URL", DEFAULT_GOOGLE_REVOKE_URL)?,
        api_base: url("GOOGLE_API_BASE", DEFAULT_GOOGLE_API_BASE)?
            .trim_end_matches('/')
            .to_string(),
    }))
}

/// `https://host[:port]` with no path or trailing slash. Plain http only for loopback hosts.
fn check_public_url(url: &str) -> Result<(), &'static str> {
    let (scheme, authority) = url.split_once("://").ok_or("expected https://host")?;
    if authority.is_empty() || authority.contains(['/', '?', '#', '@']) {
        return Err("expected scheme and host only, no path or trailing slash");
    }
    let host = authority
        .rsplit_once(':')
        .map_or(authority, |(h, _)| h)
        .to_ascii_lowercase();
    let loopback = host == "127.0.0.1" || host == "localhost";
    match scheme {
        "https" => Ok(()),
        "http" if loopback => Ok(()),
        _ => Err("must be https (http is allowed only for 127.0.0.1 and localhost)"),
    }
}

fn sync_interval(get: &impl Fn(&str) -> Option<String>) -> Result<Duration, ConfigError> {
    let Some(raw) = optional(get, "SYNC_INTERVAL_SECS") else {
        return Ok(Duration::from_secs(DEFAULT_SYNC_INTERVAL_SECS));
    };
    match raw.parse::<u64>() {
        Ok(n) if n >= MIN_SYNC_INTERVAL_SECS => Ok(Duration::from_secs(n)),
        _ => Err(ConfigError::Invalid {
            key: "SYNC_INTERVAL_SECS",
            value: raw,
            reason: format!(
                "expected a whole number of seconds, at least {MIN_SYNC_INTERVAL_SECS}"
            ),
        }),
    }
}

/// An empty value counts as unset, so `FOO=` in an env file behaves like omitting it.
fn optional(get: &impl Fn(&str) -> Option<String>, key: &str) -> Option<String> {
    get(key).filter(|v| !v.is_empty())
}

/// Accepts exactly `true` or `false`; a typo must not silently weaken a security setting.
fn parse_bool(
    get: &impl Fn(&str) -> Option<String>,
    key: &'static str,
    default: bool,
) -> Result<bool, ConfigError> {
    match optional(get, key).as_deref() {
        None => Ok(default),
        Some("true") => Ok(true),
        Some("false") => Ok(false),
        Some(other) => Err(ConfigError::Invalid {
            key,
            value: other.to_string(),
            reason: "expected true or false".into(),
        }),
    }
}

/// Reads a REQUIRED secret (API key, signing key, ...) and fails when it is missing or empty.
/// Call it from `Config::from_lookup` and store the result in a field, so a deploy with a
/// missing secret fails at startup instead of on the first request that needs it:
///
/// ```ignore
/// session_secret: required(&get, "SESSION_SECRET")?,
/// ```
pub fn required(
    get: &impl Fn(&str) -> Option<String>,
    key: &'static str,
) -> Result<String, ConfigError> {
    optional(get, key).ok_or(ConfigError::Missing(key))
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;

    fn lookup(vars: &[(&str, &str)]) -> impl Fn(&str) -> Option<String> {
        let map: HashMap<String, String> = vars
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect();
        move |key| map.get(key).cloned()
    }

    #[test]
    fn defaults() {
        let c = Config::from_lookup(lookup(&[])).unwrap();
        assert_eq!(c.addr, "127.0.0.1:3310".parse().unwrap());
        assert_eq!(c.database_path, PathBuf::from("./data/basal.db"));
        assert!(c.cookie_secure);
        assert!(c.google.is_none());
        assert_eq!(c.sync_interval, Duration::from_secs(1800));
    }

    #[test]
    fn overrides_and_empty_means_unset() {
        let c = Config::from_lookup(lookup(&[
            ("ADDR", "0.0.0.0:8080"),
            ("DATABASE_PATH", "/var/lib/x.db"),
            ("COOKIE_SECURE", ""),
        ]))
        .unwrap();
        assert_eq!(c.addr, "0.0.0.0:8080".parse().unwrap());
        assert_eq!(c.database_path, PathBuf::from("/var/lib/x.db"));
        assert!(c.cookie_secure);
    }

    const KEY: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";

    fn google_vars(
        public_url: &'static str,
        key: &'static str,
    ) -> Vec<(&'static str, &'static str)> {
        vec![
            ("GOOGLE_CLIENT_ID", "cid"),
            ("GOOGLE_CLIENT_SECRET", "csecret"),
            ("PUBLIC_URL", public_url),
            ("TOKEN_ENCRYPTION_KEY", key),
        ]
    }

    #[test]
    fn google_all_set() {
        let c =
            Config::from_lookup(lookup(&google_vars("https://basal.example.com", KEY))).unwrap();
        let g = c.google.unwrap();
        assert_eq!(
            g.redirect_uri(),
            "https://basal.example.com/api/google/callback"
        );
        assert_eq!(g.token_key[31], 31);
        assert_eq!(g.api_base, DEFAULT_GOOGLE_API_BASE);
        assert_eq!(g.auth_url, DEFAULT_GOOGLE_AUTH_URL);
        assert!(!format!("{g:?}").contains("csecret"));
    }

    #[test]
    fn google_endpoint_overrides() {
        let mut vars = google_vars("http://127.0.0.1:3398", KEY);
        vars.push(("GOOGLE_API_BASE", "http://127.0.0.1:3399/v4/"));
        vars.push(("GOOGLE_TOKEN_URL", "http://127.0.0.1:3399/token"));
        let g = Config::from_lookup(lookup(&vars)).unwrap().google.unwrap();
        assert_eq!(g.api_base, "http://127.0.0.1:3399/v4");
        assert_eq!(g.token_url, "http://127.0.0.1:3399/token");
        assert_eq!(g.revoke_url, DEFAULT_GOOGLE_REVOKE_URL);
    }

    #[test]
    fn google_bad_override_urls_fail() {
        for (key, value) in [
            ("GOOGLE_AUTH_URL", "not a url"),
            ("GOOGLE_TOKEN_URL", "ftp://x.example/token"),
            ("GOOGLE_API_BASE", "/v4"),
        ] {
            let mut vars = google_vars("https://x.example", KEY);
            vars.push((key, value));
            let err = Config::from_lookup(lookup(&vars)).unwrap_err();
            assert!(
                matches!(err, ConfigError::Invalid { key: k, .. } if k == key),
                "{key}: {err}"
            );
        }
    }

    #[test]
    fn google_partial_fails() {
        let mut vars = google_vars("https://x.example", KEY);
        vars.remove(1);
        let err = Config::from_lookup(lookup(&vars)).unwrap_err();
        assert!(
            matches!(err, ConfigError::PartialGoogle(ref m) if m == "GOOGLE_CLIENT_SECRET"),
            "{err}"
        );
    }

    #[test]
    fn google_bad_values_fail() {
        for url in [
            "http://basal.example.com",
            "https://basal.example.com/",
            "https://basal.example.com/x",
            "basal.example.com",
            "http://127.0.0.2",
        ] {
            let err = Config::from_lookup(lookup(&google_vars(url, KEY))).unwrap_err();
            assert!(
                matches!(
                    err,
                    ConfigError::Invalid {
                        key: "PUBLIC_URL",
                        ..
                    }
                ),
                "{url}"
            );
        }
        for ok in [
            "http://localhost:3398",
            "http://127.0.0.1",
            "https://h.example:8443",
        ] {
            assert!(
                Config::from_lookup(lookup(&google_vars(ok, KEY))).is_ok(),
                "{ok}"
            );
        }
        // 31 bytes, and not base64.
        for key in [
            "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHg==",
            "not base64!",
        ] {
            let err =
                Config::from_lookup(lookup(&google_vars("https://x.example", key))).unwrap_err();
            assert!(
                matches!(
                    err,
                    ConfigError::Invalid {
                        key: "TOKEN_ENCRYPTION_KEY",
                        ..
                    }
                ),
                "{key}"
            );
            assert!(!err.to_string().contains(key));
        }
    }

    #[test]
    fn sync_interval_parsing() {
        let parse = |v: &str| Config::from_lookup(lookup(&[("SYNC_INTERVAL_SECS", v)]));
        assert_eq!(
            parse("300").unwrap().sync_interval,
            Duration::from_secs(300)
        );
        assert_eq!(parse("").unwrap().sync_interval, Duration::from_secs(1800));
        for bad in ["299", "abc", "-5"] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn malformed_addr_fails() {
        let err = Config::from_lookup(lookup(&[("ADDR", "not-an-addr")])).unwrap_err();
        assert!(
            matches!(err, ConfigError::Invalid { key: "ADDR", .. }),
            "{err}"
        );
    }

    #[test]
    fn required_secret() {
        let get = lookup(&[("SET", "s3cret"), ("EMPTY", "")]);
        assert_eq!(required(&get, "SET").unwrap(), "s3cret");
        assert!(matches!(
            required(&get, "MISSING"),
            Err(ConfigError::Missing("MISSING"))
        ));
        assert!(matches!(
            required(&get, "EMPTY"),
            Err(ConfigError::Missing("EMPTY"))
        ));
    }

    #[test]
    fn cookie_secure_parsing() {
        let parse = |v: &str| Config::from_lookup(lookup(&[("COOKIE_SECURE", v)]));
        assert!(parse("true").unwrap().cookie_secure);
        assert!(!parse("false").unwrap().cookie_secure);
        // Empty counts as unset, and unset means secure.
        assert!(parse("").unwrap().cookie_secure);
        for bad in ["TRUE", "1", "yes", "0", "no", "False"] {
            let err = parse(bad).unwrap_err();
            assert!(
                matches!(
                    err,
                    ConfigError::Invalid {
                        key: "COOKIE_SECURE",
                        ..
                    }
                ),
                "{bad}: {err}"
            );
        }
    }
}
