//! Baselines and scores, exactly as `docs/scores.md` defines them. Pure functions: callers
//! pass in the values; nothing here touches the database. The tests pin every number there.

use serde::Serialize;

/// Days with a value needed before a typical range exists.
pub const MIN_BASELINE_DAYS: usize = 7;
/// Window for typical ranges and score averages: `d-30 … d-1`.
pub const BASELINE_WINDOW_DAYS: u64 = 30;
/// Window for the observed range: `d-89 … d`.
pub const OBSERVED_WINDOW_DAYS: u64 = 90;

const SLEEP_TARGET_MIN: f64 = 480.0;

/// The minimum half-width of a typical range, per metric.
pub fn floor(metric: &str) -> f64 {
    match metric {
        "resting_hr" => 1.0,
        "hrv" => 2.0,
        "spo2" => 0.5,
        "breathing_rate" => 0.3,
        "skin_temp" => 0.1,
        "steps" => 500.0,
        "distance" => 400.0,
        // sleep_duration, and per-stage minutes on the sleep screen.
        "sleep_score" | "recovery_score" => 3.0,
        _ => 15.0,
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Typical {
    pub low: f64,
    pub high: f64,
    pub average: f64,
    pub days: usize,
    #[serde(skip)]
    pub sd_eff: f64,
}

/// Mean ± max(population SD, floor) over the prior values; `None` under 7 values.
pub fn typical(prior: &[f64], floor: f64) -> Option<Typical> {
    if prior.len() < MIN_BASELINE_DAYS {
        return None;
    }
    let n = prior.len() as f64;
    let average = prior.iter().sum::<f64>() / n;
    let var = prior.iter().map(|v| (v - average).powi(2)).sum::<f64>() / n;
    let sd_eff = var.sqrt().max(floor);
    Some(Typical {
        low: average - sd_eff,
        high: average + sd_eff,
        average,
        days: prior.len(),
        sd_eff,
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    Below,
    Within,
    Above,
    NoBaseline,
    NoData,
}

pub fn verdict(value: Option<f64>, typical: Option<&Typical>) -> Verdict {
    match (value, typical) {
        (None, _) => Verdict::NoData,
        (Some(_), None) => Verdict::NoBaseline,
        (Some(v), Some(t)) if v < t.low => Verdict::Below,
        (Some(v), Some(t)) if v > t.high => Verdict::Above,
        _ => Verdict::Within,
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Observed {
    pub min: f64,
    pub max: f64,
}

pub fn observed(values: impl IntoIterator<Item = f64>) -> Option<Observed> {
    values.into_iter().fold(None, |acc, v| match acc {
        None => Some(Observed { min: v, max: v }),
        Some(o) => Some(Observed {
            min: o.min.min(v),
            max: o.max.max(v),
        }),
    })
}

/// Index of the main sleep among sessions ending on one date: Google's main flag first, else
/// the longest by `in_bed_min` (the first one wins a tie).
pub fn pick_main(candidates: &[(bool, i64)]) -> Option<usize> {
    candidates.iter().position(|(main, _)| *main).or_else(|| {
        candidates
            .iter()
            .enumerate()
            .rev()
            .max_by_key(|(_, (_, in_bed))| *in_bed)
            .map(|(i, _)| i)
    })
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Component {
    pub key: &'static str,
    pub label: &'static str,
    pub weight: f64,
    pub score: i64,
    pub detail: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Score {
    pub value: Option<i64>,
    pub label: Option<&'static str>,
    pub headline: String,
    pub unavailable_reason: Option<&'static str>,
    pub average: Option<i64>,
    pub components: Vec<Component>,
}

impl Score {
    fn unavailable(reason: &'static str, headline: String) -> Self {
        Self {
            value: None,
            label: None,
            headline,
            unavailable_reason: Some(reason),
            average: None,
            components: vec![],
        }
    }
}

/// `7h 12m`.
pub fn hm(minutes: i64) -> String {
    format!("{}h {}m", minutes / 60, minutes % 60)
}

fn pct(x: f64) -> i64 {
    (100.0 * x).round() as i64
}

/// `round(100 * Σ weight * sub)`, plus each component's own `round(100 * sub)`.
fn combine(parts: Vec<(&'static str, &'static str, f64, f64, String)>) -> (i64, Vec<Component>) {
    let total: f64 = parts.iter().map(|(_, _, w, sub, _)| w * sub).sum();
    let components = parts
        .into_iter()
        .map(|(key, label, weight, sub, detail)| Component {
            key,
            label,
            weight,
            score: pct(sub),
            detail,
        })
        .collect();
    (pct(total), components)
}

pub struct SleepInput {
    /// A stage sleep (awake/REM/light/deep), not classic.
    pub stages: bool,
    pub asleep: i64,
    pub in_bed: i64,
    /// Deep plus REM minutes (stage sleeps only).
    pub restorative: i64,
}

pub fn sleep_label(score: i64) -> &'static str {
    match score {
        80.. => "Good",
        60..=79 => "Fair",
        _ => "Low",
    }
}

pub fn sleep_score(input: Option<&SleepInput>) -> Score {
    let Some(s) = input else {
        return Score::unavailable("no_sleep", "No sleep recorded for this night.".into());
    };
    let asleep = s.asleep as f64;
    let ratio = if s.in_bed > 0 {
        asleep / s.in_bed as f64
    } else {
        0.0
    };
    let duration = (asleep / SLEEP_TARGET_MIN).min(1.0);
    let efficiency = ((ratio - 0.75) / 0.20).clamp(0.0, 1.0);
    let duration_detail = format!("{} asleep against an 8h target", hm(s.asleep));
    let efficiency_detail = format!("{}% of time in bed asleep", pct(ratio));
    let (parts, headline) = if s.stages && s.asleep > 0 {
        let share = s.restorative as f64 / asleep;
        (
            vec![
                ("duration", "Duration", 0.50, duration, duration_detail),
                (
                    "efficiency",
                    "Efficiency",
                    0.20,
                    efficiency,
                    efficiency_detail,
                ),
                (
                    "restoration",
                    "Restoration",
                    0.30,
                    (share / 0.40).min(1.0),
                    format!("{}% deep or REM, target 40%", pct(share)),
                ),
            ],
            format!(
                "{} asleep, {} of it deep or REM.",
                hm(s.asleep),
                hm(s.restorative)
            ),
        )
    } else {
        (
            vec![
                ("duration", "Duration", 0.70, duration, duration_detail),
                (
                    "efficiency",
                    "Efficiency",
                    0.30,
                    efficiency,
                    efficiency_detail,
                ),
            ],
            format!(
                "{} asleep, {}% of your time in bed.",
                hm(s.asleep),
                pct(ratio)
            ),
        )
    };
    let (value, components) = combine(parts);
    Score {
        value: Some(value),
        label: Some(sleep_label(value)),
        headline,
        unavailable_reason: None,
        average: None,
        components,
    }
}

/// One of the two recovery vitals on date `d`.
pub struct VitalInput {
    pub value: Option<f64>,
    pub typical: Option<Typical>,
    /// Values in `d-30 … d-1` (for the "3 of 7 so far" count).
    pub prior_days: usize,
}

pub fn recovery_label(score: i64) -> &'static str {
    match score {
        70.. => "Recovered",
        40..=69 => "Moderate",
        _ => "Low",
    }
}

fn f(z: f64) -> f64 {
    (0.6 + 0.2 * z).clamp(0.0, 1.0)
}

pub fn recovery_score(hrv: &VitalInput, rhr: &VitalInput, sleep_score: Option<i64>) -> Score {
    let (Some(h), Some(r)) = (hrv.value, rhr.value) else {
        return if hrv.value.is_none() {
            Score::unavailable("no_hrv", "No HRV reading for this morning yet.".into())
        } else {
            Score::unavailable(
                "no_resting_hr",
                "No resting heart rate for this morning yet.".into(),
            )
        };
    };
    let (Some(th), Some(tr)) = (&hrv.typical, &rhr.typical) else {
        let so_far = hrv.prior_days.min(rhr.prior_days).min(MIN_BASELINE_DAYS);
        return Score::unavailable(
            "building_baseline",
            format!(
                "Basal needs 7 days of HRV and resting heart rate to score recovery. \
                 {so_far} of 7 so far."
            ),
        );
    };
    let z_hrv = (h - th.average) / th.sd_eff;
    let z_rhr = (tr.average - r) / tr.sd_eff;
    let hrv_detail = format!(
        "{} ms against your usual {} ms",
        h.round(),
        th.average.round()
    );
    let rhr_detail = format!(
        "{} bpm against your usual {} bpm",
        r.round(),
        tr.average.round()
    );
    let parts = match sleep_score {
        Some(s) => vec![
            ("hrv", "HRV", 0.50, f(z_hrv), hrv_detail),
            (
                "resting_hr",
                "Resting heart rate",
                0.25,
                f(z_rhr),
                rhr_detail,
            ),
            (
                "sleep",
                "Sleep",
                0.25,
                s as f64 / 100.0,
                format!("Sleep score {s}"),
            ),
        ],
        None => vec![
            ("hrv", "HRV", 0.65, f(z_hrv), hrv_detail),
            (
                "resting_hr",
                "Resting heart rate",
                0.35,
                f(z_rhr),
                rhr_detail,
            ),
        ],
    };
    let (value, components) = combine(parts);
    Score {
        value: Some(value),
        label: Some(recovery_label(value)),
        headline: recovery_headline(h, th.average, r, tr.average),
        unavailable_reason: None,
        average: None,
        components,
    }
}

fn recovery_headline(hrv: f64, hrv_avg: f64, rhr: f64, rhr_avg: f64) -> String {
    let p = (100.0 * (hrv - hrv_avg) / hrv_avg).round() as i64;
    let hrv_clause = if p.abs() < 5 {
        "HRV is at your usual".to_string()
    } else {
        let dir = if p > 0 { "above" } else { "below" };
        format!("HRV is {}% {dir} your usual", p.abs())
    };
    let diff = (rhr - rhr_avg).round() as i64;
    let rhr_clause = if diff.abs() < 2 {
        "resting heart rate is steady".to_string()
    } else {
        let dir = if diff > 0 { "above" } else { "below" };
        format!("resting heart rate is {} bpm {dir} your usual", diff.abs())
    };
    format!("{hrv_clause} and {rhr_clause}.")
}

/// Mean score over `d-30 … d-1`; needs 7 or more scored days.
pub fn score_average(prior: &[i64]) -> Option<i64> {
    (prior.len() >= MIN_BASELINE_DAYS)
        .then(|| (prior.iter().sum::<i64>() as f64 / prior.len() as f64).round() as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vital(value: f64, prior: &[f64], metric: &str) -> VitalInput {
        VitalInput {
            value: Some(value),
            typical: typical(prior, floor(metric)),
            prior_days: prior.len(),
        }
    }

    #[test]
    fn typical_range_mean_sd_and_floor() {
        // mean 60, population SD 2 (values 58 and 62 alternate).
        let prior = [58.0, 62.0, 58.0, 62.0, 58.0, 62.0, 58.0, 62.0];
        let t = typical(&prior, 1.0).unwrap();
        assert_eq!((t.average, t.low, t.high, t.days), (60.0, 58.0, 62.0, 8));
        // A steady week: SD 0, the floor sets the half-width.
        let t = typical(&[64.0; 7], floor("hrv")).unwrap();
        assert_eq!((t.low, t.high), (62.0, 66.0));
        assert!(typical(&[64.0; 6], 2.0).is_none(), "needs 7 values");
    }

    #[test]
    fn floors_per_metric() {
        for (m, f) in [
            ("resting_hr", 1.0),
            ("hrv", 2.0),
            ("spo2", 0.5),
            ("breathing_rate", 0.3),
            ("skin_temp", 0.1),
            ("steps", 500.0),
            ("distance", 400.0),
            ("sleep_duration", 15.0),
            ("sleep_score", 3.0),
            ("recovery_score", 3.0),
        ] {
            assert_eq!(floor(m), f, "{m}");
        }
    }

    #[test]
    fn verdicts() {
        let t = typical(&[58.0, 62.0, 58.0, 62.0, 58.0, 62.0, 58.0, 62.0], 1.0).unwrap();
        assert_eq!(verdict(Some(57.9), Some(&t)), Verdict::Below);
        assert_eq!(verdict(Some(58.0), Some(&t)), Verdict::Within);
        assert_eq!(verdict(Some(62.0), Some(&t)), Verdict::Within);
        assert_eq!(verdict(Some(62.1), Some(&t)), Verdict::Above);
        assert_eq!(verdict(Some(60.0), None), Verdict::NoBaseline);
        assert_eq!(verdict(None, Some(&t)), Verdict::NoData);
        assert_eq!(
            serde_json::to_value(Verdict::NoBaseline).unwrap(),
            "no_baseline"
        );
    }

    #[test]
    fn observed_range() {
        assert_eq!(
            observed([3.0, 1.0, 2.0]),
            Some(Observed { min: 1.0, max: 3.0 })
        );
        assert_eq!(observed([]), None);
    }

    #[test]
    fn main_sleep_pick() {
        assert_eq!(pick_main(&[(false, 500), (true, 60)]), Some(1), "flag wins");
        assert_eq!(
            pick_main(&[(false, 60), (false, 450), (false, 90)]),
            Some(1),
            "longest"
        );
        assert_eq!(
            pick_main(&[(false, 450), (false, 450)]),
            Some(0),
            "first on a tie"
        );
        assert_eq!(pick_main(&[]), None);
    }

    #[test]
    fn sleep_score_stages() {
        // 7h 12m asleep, 475 min in bed (91%), 2h 31m deep or REM (35%).
        let s = sleep_score(Some(&SleepInput {
            stages: true,
            asleep: 432,
            in_bed: 475,
            restorative: 151,
        }));
        // 0.5*0.9 + 0.2*0.797 + 0.3*0.874 = 0.8716
        assert_eq!(s.value, Some(87));
        assert_eq!(s.label, Some("Good"));
        assert_eq!(s.headline, "7h 12m asleep, 2h 31m of it deep or REM.");
        let c = &s.components;
        assert_eq!(
            c.iter()
                .map(|c| (c.key, c.weight, c.score))
                .collect::<Vec<_>>(),
            [
                ("duration", 0.5, 90),
                ("efficiency", 0.2, 80),
                ("restoration", 0.3, 87)
            ]
        );
        assert_eq!(c[0].detail, "7h 12m asleep against an 8h target");
        assert_eq!(c[1].detail, "91% of time in bed asleep");
        assert_eq!(c[2].detail, "35% deep or REM, target 40%");
        assert_eq!(c[0].label, "Duration");
    }

    #[test]
    fn sleep_score_classic_and_caps() {
        let s = sleep_score(Some(&SleepInput {
            stages: false,
            asleep: 432,
            in_bed: 475,
            restorative: 0,
        }));
        // 0.7*0.9 + 0.3*0.797 = 0.869
        assert_eq!(s.value, Some(87));
        assert_eq!(s.headline, "7h 12m asleep, 91% of your time in bed.");
        assert_eq!(
            s.components
                .iter()
                .map(|c| (c.key, c.weight))
                .collect::<Vec<_>>(),
            [("duration", 0.7), ("efficiency", 0.3)]
        );
        // 8h+ asleep, 95%+ efficient, 40%+ restorative: everything caps at 1.
        let full = sleep_score(Some(&SleepInput {
            stages: true,
            asleep: 500,
            in_bed: 520,
            restorative: 250,
        }));
        assert_eq!(full.value, Some(100));
        // Efficiency maps 75% to 0: 300 of 400 asleep, 300/480 duration only.
        let low = sleep_score(Some(&SleepInput {
            stages: false,
            asleep: 300,
            in_bed: 400,
            restorative: 0,
        }));
        assert_eq!(low.components[1].score, 0);
        assert_eq!(low.value, Some(44), "0.7 * 0.625 = 0.4375");
        assert_eq!(low.label, Some("Low"));
        assert_eq!(sleep_label(60), "Fair");
        assert_eq!(sleep_label(79), "Fair");
        assert_eq!(sleep_label(59), "Low");
        assert_eq!(sleep_label(80), "Good");
    }

    #[test]
    fn stage_sleep_with_no_sleep_drops_restoration() {
        let s = sleep_score(Some(&SleepInput {
            stages: true,
            asleep: 0,
            in_bed: 30,
            restorative: 0,
        }));
        assert_eq!(s.value, Some(0));
        assert_eq!(s.components.len(), 2);
        assert_eq!(s.components[0].weight, 0.7);
    }

    #[test]
    fn no_sleep() {
        let s = sleep_score(None);
        assert_eq!(s.value, None);
        assert_eq!(s.label, None);
        assert_eq!(s.unavailable_reason, Some("no_sleep"));
        assert_eq!(s.headline, "No sleep recorded for this night.");
        assert!(s.components.is_empty());
    }

    // 10 prior days at exactly 64 ms / 58 bpm: SD 0, so the floors (2 ms, 1 bpm) apply.
    const HRV_PRIOR: [f64; 10] = [64.0; 10];
    const RHR_PRIOR: [f64; 10] = [58.0; 10];

    #[test]
    fn recovery_baseline_day() {
        let hrv = vital(64.0, &HRV_PRIOR, "hrv");
        let rhr = vital(58.0, &RHR_PRIOR, "resting_hr");
        let s = recovery_score(&hrv, &rhr, Some(80));
        assert_eq!(s.value, Some(65), "0.5*0.6 + 0.25*0.6 + 0.25*0.8");
        assert_eq!(s.label, Some("Moderate"));
        assert_eq!(
            s.headline,
            "HRV is at your usual and resting heart rate is steady."
        );
        assert_eq!(
            s.components
                .iter()
                .map(|c| (c.key, c.weight, c.score))
                .collect::<Vec<_>>(),
            [
                ("hrv", 0.5, 60),
                ("resting_hr", 0.25, 60),
                ("sleep", 0.25, 80)
            ]
        );
        assert_eq!(s.components[0].detail, "64 ms against your usual 64 ms");
        assert_eq!(s.components[1].detail, "58 bpm against your usual 58 bpm");
        assert_eq!(s.components[2].detail, "Sleep score 80");
        assert_eq!(s.components[1].label, "Resting heart rate");

        let no_sleep = recovery_score(&hrv, &rhr, None);
        assert_eq!(no_sleep.value, Some(60), "0.65*0.6 + 0.35*0.6");
        assert_eq!(
            no_sleep
                .components
                .iter()
                .map(|c| c.weight)
                .collect::<Vec<_>>(),
            [0.65, 0.35]
        );
    }

    #[test]
    fn recovery_z_scores_and_clamps() {
        // HRV two SD (2 ms floor) better: f = 1.0. RHR three SD worse: f = 0.
        let s = recovery_score(
            &vital(68.0, &HRV_PRIOR, "hrv"),
            &vital(61.0, &RHR_PRIOR, "resting_hr"),
            Some(81),
        );
        assert_eq!(
            s.components.iter().map(|c| c.score).collect::<Vec<_>>(),
            [100, 0, 81]
        );
        assert_eq!(s.value, Some(70), "0.5 + 0 + 0.2025");
        assert_eq!(s.label, Some("Recovered"));
        assert_eq!(
            s.headline,
            "HRV is 6% above your usual and resting heart rate is 3 bpm above your usual."
        );
        assert_eq!(recovery_label(39), "Low");
        assert_eq!(recovery_label(40), "Moderate");
    }

    #[test]
    fn recovery_headline_wording() {
        assert_eq!(
            recovery_headline(72.0, 64.0, 58.4, 58.0),
            "HRV is 13% above your usual and resting heart rate is steady."
        );
        assert_eq!(
            recovery_headline(56.0, 64.0, 55.0, 58.0),
            "HRV is 13% below your usual and resting heart rate is 3 bpm below your usual."
        );
        // |pct| < 5 and |diff| < 2 are "usual" and "steady".
        assert_eq!(
            recovery_headline(66.8, 64.0, 59.4, 58.0),
            "HRV is at your usual and resting heart rate is steady."
        );
    }

    #[test]
    fn recovery_unavailable_reasons() {
        let none = VitalInput {
            value: None,
            typical: None,
            prior_days: 0,
        };
        let s = recovery_score(&none, &vital(58.0, &RHR_PRIOR, "resting_hr"), Some(80));
        assert_eq!(s.unavailable_reason, Some("no_hrv"));
        let s = recovery_score(&vital(64.0, &HRV_PRIOR, "hrv"), &none, None);
        assert_eq!(s.unavailable_reason, Some("no_resting_hr"));

        let s = recovery_score(
            &vital(64.0, &[64.0; 3], "hrv"),
            &vital(58.0, &[58.0; 5], "resting_hr"),
            Some(80),
        );
        assert_eq!(s.unavailable_reason, Some("building_baseline"));
        assert_eq!(s.value, None);
        assert_eq!(
            s.headline,
            "Basal needs 7 days of HRV and resting heart rate to score recovery. 3 of 7 so far."
        );
        // One has a baseline, the other does not: still building.
        let s = recovery_score(
            &vital(64.0, &HRV_PRIOR, "hrv"),
            &vital(58.0, &[58.0; 6], "resting_hr"),
            None,
        );
        assert_eq!(s.unavailable_reason, Some("building_baseline"));
        assert!(s.headline.ends_with("6 of 7 so far."));
    }

    #[test]
    fn averages() {
        assert_eq!(score_average(&[80, 81, 82, 83, 84, 85, 86]), Some(83));
        assert_eq!(score_average(&[80; 6]), None);
        assert_eq!(hm(432), "7h 12m");
        assert_eq!(hm(45), "0h 45m");
    }
}
