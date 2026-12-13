//! Civil dates and local timestamps. Stored times are unix seconds (UTC) plus the event's UTC
//! offset in seconds; the API shows them as RFC 3339 with that offset.

use chrono::{DateTime, FixedOffset, NaiveDate, Utc};

pub fn local_date(utc: i64, offset_s: i32) -> NaiveDate {
    DateTime::from_timestamp(utc + i64::from(offset_s), 0)
        .unwrap_or_default()
        .date_naive()
}

/// `2026-12-14T06:41:00+05:30`. An offset outside ±24 h falls back to UTC.
pub fn rfc3339(utc: i64, offset_s: i32) -> String {
    let offset = FixedOffset::east_opt(offset_s).unwrap_or(FixedOffset::east_opt(0).unwrap());
    DateTime::from_timestamp(utc, 0)
        .unwrap_or_default()
        .with_timezone(&offset)
        .to_rfc3339()
}

/// RFC 3339 in UTC, for server-side times (`last_sync_at`, `connected_at`).
pub fn rfc3339_utc(utc: i64) -> String {
    rfc3339(utc, 0).replace("+00:00", "Z")
}

pub fn utc_today(now: i64) -> NaiveDate {
    DateTime::<Utc>::from_timestamp(now, 0)
        .unwrap_or_default()
        .date_naive()
}

/// Strict `YYYY-MM-DD`.
pub fn parse_date(s: &str) -> Option<NaiveDate> {
    (s.len() == 10)
        .then(|| NaiveDate::parse_from_str(s, "%Y-%m-%d").ok())
        .flatten()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_times() {
        // 2026-12-14T01:11:00Z
        let t = 1_797_210_660;
        assert_eq!(rfc3339(t, 19800), "2026-12-14T06:41:00+05:30");
        assert_eq!(rfc3339(t, -18000), "2026-12-13T20:11:00-05:00");
        assert_eq!(rfc3339_utc(t), "2026-12-14T01:11:00Z");
        assert_eq!(local_date(t, -18000).to_string(), "2026-12-13");
        assert_eq!(utc_today(t).to_string(), "2026-12-14");
    }

    #[test]
    fn dates_parse_strictly() {
        assert!(parse_date("2026-12-14").is_some());
        for bad in [
            "2026-12-1",
            "2026-13-01",
            "14-12-2026",
            "",
            "2026-12-14T00:00",
        ] {
            assert!(parse_date(bad).is_none(), "{bad}");
        }
    }
}
