# Baselines and scores

Basal computes everything here from synced data **when it is read**, so a formula change takes effect for all past days without a migration. Google Health has no sleep score, readiness score or cardio load in its API, so these numbers are Basal's own. They are deliberately simple, and the app shows the working for each one ("How this is calculated").

The implementation lives in `backend/src/scores.rs`. The unit tests there pin every number in this document.

## Typical range (baseline)

For a metric `m` on date `d`:

1. Take the daily values of `m` on dates `d-30 … d-1`. The day itself is excluded, so a bad night does not widen its own band. Skip missing days.
2. If fewer than **7** values remain, there is no baseline: `typical = null`, and the verdict is `no_baseline`.
3. `average` = mean. `sd` = population standard deviation. `sd_eff = max(sd, floor(m))`.
4. `low = average - sd_eff`, `high = average + sd_eff`.
5. Verdict: `value < low` → `below`, `value > high` → `above`, otherwise `within`. A null value gives `no_data`.

| Metric | Daily value | Unit | `floor` (minimum half-width) |
|---|---|---|---|
| `resting_hr` | `daily-resting-heart-rate.beatsPerMinute` | bpm | 1.0 |
| `hrv` | `daily-heart-rate-variability.averageHeartRateVariabilityMilliseconds` (RMSSD) | ms | 2.0 |
| `spo2` | `daily-oxygen-saturation.averagePercentage` | % | 0.5 |
| `breathing_rate` | `daily-respiratory-rate.breathsPerMinute` | br/min | 0.3 |
| `skin_temp` | `nightlyTemperatureCelsius - baselineTemperatureCelsius` from `daily-sleep-temperature-derivations` | °C | 0.1 |
| `steps` | daily step total | steps | 500 |
| `distance` | daily distance | m | 400 |
| `sleep_duration` | `asleep_min` of the main sleep | min | 15 |
| `sleep_score`, `recovery_score` | the scores below | score | 3 |

The floor stops a very steady week from producing a band so narrow that every small wobble reads as "above usual".

**Observed range** (the RangeBar track) is the min and max daily value over `d-89 … d`, with today included.

## Main sleep

The sleep for date `d` is the session that **ended** on civil date `d`. If several did, pick the one Google flags as main (`metadata.mainSleep` or `metadata.main`). If none is flagged, pick the longest by `in_bed_min`. Naps are stored but not scored in v1.

## Sleep score (0–100)

Inputs come from the main sleep:

- `asleep` = minutes asleep
- `in_bed` = minutes in the sleep period
- `restorative` = minutes of deep plus REM (stage sleeps only)

| Component | Sub-score (0–1) | Weight (stages) | Weight (classic) |
|---|---|---|---|
| `duration` | `min(1, asleep / 480)` | 0.50 | 0.70 |
| `efficiency` | `clamp((asleep / in_bed - 0.75) / 0.20, 0, 1)` | 0.20 | 0.30 |
| `restoration` | `min(1, (restorative / asleep) / 0.40)` | 0.30 | n/a |

`score = round(100 * Σ weight * sub)`. Each component reports `score = round(100 * sub)` and its effective weight.

- The 480-minute target is 8 hours. It is fixed in v1. A per-user sleep target is a v2 setting.
- Efficiency maps 75% to 0 and 95% to 1.
- Restoration targets 40% deep plus REM. Typical adult nights are about 15–20% deep and 20–25% REM.
- A classic sleep (no stages), a stage sleep with `asleep = 0`, and a stage sleep whose stages are not ready (Google's `processed = false`, or no stage segments) drop restoration, and the classic weights are used. Otherwise a sleep scored in the morning, before Google finishes computing stages, would read about 25 points low and jump later in the day.

Labels: **Good** (80 or more), **Fair** (60–79), **Low** (under 60).

Headline examples:

- Stages: "7h 12m asleep, 2h 31m of it deep or REM."
- Classic: "7h 12m asleep, 91% of your time in bed."
- None: "No sleep recorded for this night." (`unavailable_reason = no_sleep`)

Component `detail` examples:

- "7h 12m asleep against an 8h target"
- "91% of time in bed asleep"
- "35% deep or REM, target 40%"

## Recovery score (0–100)

Recovery compares this morning's HRV and resting heart rate with the user's own baseline, then mixes in last night's sleep score.

1. `hrv` = HRV for date `d`. `rhr` = resting HR for date `d`. Both need a baseline (7 or more prior values).
   - If either value is missing: `no_hrv` or `no_resting_hr`.
   - If a value exists but has no baseline: `building_baseline`. The headline then counts progress: "Basal needs 7 days of HRV and resting heart rate to score recovery. 3 of 7 so far."
2. `z_hrv = (hrv - avg_hrv) / sd_eff_hrv` (higher HRV is better). `z_rhr = (avg_rhr - rhr) / sd_eff_rhr` (lower RHR is better).
3. `f(z) = clamp(0.6 + 0.2 * z, 0, 1)`. A day exactly at baseline scores 0.6. Two SD better scores 1.0, and three SD worse scores 0.
4. Weights:

| Component | Sub-score | Weight (with sleep score) | Weight (no sleep score) |
|---|---|---|---|
| `hrv` | `f(z_hrv)` | 0.50 | 0.65 |
| `resting_hr` | `f(z_rhr)` | 0.25 | 0.35 |
| `sleep` | `sleep_score / 100` | 0.25 | n/a |

`score = round(100 * Σ weight * sub)`. A typical day (both at baseline, sleep score 80) gives 0.5·0.6 + 0.25·0.6 + 0.25·0.8 = 0.65, which rounds to **65**.

Labels: **Recovered** (70 or more), **Moderate** (40–69), **Low** (under 40).

Headline: one clause for HRV and one for resting HR, joined with "and".

- **HRV:** `pct = round(100 * (hrv - avg) / avg)`.
  - If `|pct| < 5`: "HRV is at your usual".
  - Otherwise: "HRV is 12% above your usual" or "HRV is 12% below your usual".
- **Resting HR:** `diff = round(rhr - avg)`.
  - If `|diff| < 2`: "resting heart rate is steady".
  - Otherwise: "resting heart rate is 3 bpm below your usual" or "resting heart rate is 3 bpm above your usual".

Example: "HRV is 12% above your usual and resting heart rate is steady."

Component `detail` examples:

- "72 ms against your usual 64 ms"
- "57 bpm against your usual 58 bpm"
- "Sleep score 81"

## Score average (ring tick)

`average` = the mean of the score over `d-30 … d-1`. It needs 7 or more scored days, otherwise it is `null`.

## Not in v1

Strain or cardio load, a skin-temperature illness flag, per-user sleep need, and scoring naps.
