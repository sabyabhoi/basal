# UX: screens, states, copy

Components and tokens are defined in `DESIGN.md`. Data comes from `docs/openapi.yaml`. This file describes what each screen shows, in what order, and what happens in each state.

## Information architecture

```mermaid
flowchart TD
  S[Server + sign in] --> C[Connect your Fitbit]
  C --> T[Today]
  T --> R[Recovery detail]
  T --> SD[Sleep tab]
  T --> V[Vitals tab]
  T --> ST[Steps tab]
  V --> M[Vital detail]
  T --> SET[Settings]
```

- **Bottom navigation:** Today · Sleep · Vitals · Steps. Each tab keeps its own scroll position.
- **Selected day** is shared app state. Changing it on any tab with a DayPager changes it everywhere. It resets to today when the app resumes after more than 1 hour away.
- **Pull to refresh** on every tab: `POST /api/sync`, poll `GET /api/connection` every 3 s until `syncing` is false, then reload the screen.

## First run

### 1. Sign in

- **Layout:** the Basal wordmark (in `headline`), then one line: "Your Fitbit data, on a server you choose." Then Email and Password fields and a primary **Sign in** button.
- **Server row:** below the button, the line "Server: basal.sabyabhoi.com · Change". Tapping Change expands an inline Server URL field (no modal) with a hint: "Self-hosting? Enter your server's address." The URL is validated by `GET {url}/api/healthz` before sign-in.
- **Errors:** inline, under the field they belong to.

| Case | Message |
|---|---|
| Wrong email or password | "Email or password is incorrect." |
| Rate limited (429) | "Too many attempts. Try again in 12 minutes." (minutes from Retry-After) |
| Server unreachable | "Can't reach this server. Check the address and your connection." |

- There is no signup. A text link opens a short inline explainer: "Accounts are created by the server owner. If you use the hosted server, you received an invite."

### 2. Connect your Fitbit

Shown when `Connection.status` is `disconnected`.

- The title "Connect your Fitbit". A short list of three facts, each with an icon:
  - "Basal reads sleep, steps and vitals from Google Health."
  - "Your data is stored on {server host}, not shared."
  - "You can disconnect and delete it at any time."
- A primary **Connect with Google** button. It calls `POST /api/google/connect` and opens `authorize_url` with `flutter_web_auth_2` (callback scheme `basal`).
- Underneath, a quiet note: "First, sign in to the Google Health app on this phone with the same Google account."

The callback (`basal://oauth?...`) never links the account by itself. On `status=pending` the app sends the `ticket` to `POST /api/google/complete` with its own bearer token, and the server checks that the ticket belongs to this signed-in account. This stops a consent link from being completed on someone else's account. Outcomes, by callback `reason` or the `reason` in the complete response:

| Result | Behaviour |
|---|---|
| `pending` then complete answers 200 | Go to Today. Show the importing state. |
| `denied` | Stay on the screen. "You cancelled the Google step. Basal needs access to read your data." |
| `account_not_linked` | "This Google account isn't set up in Google Health yet. Open the Google Health app, sign in, then try again." |
| `missing_scopes` | "Basal needs at least one of sleep, activity or health metrics. Try again and leave the boxes ticked." |
| `invalid_state` or `exchange_failed` | "That didn't go through. Try again." |
| Browser closed with no callback | Silent. Re-check `GET /api/connection` in case it worked. |

- `not_configured` replaces the button with: "This server isn't set up for Google Health yet. If you run it, see the setup guide." The guide link opens `docs/google-health-setup.md` on GitHub.

### 3. Importing (Today, first sync)

While `backfill_complete` is false, the top of Today reads "Importing your last 90 days" with a determinate-looking but honest indicator: the SyncLine "Syncing…" plus an explainer, "This takes a minute or two. Recent days appear first." The layout skeleton is shown underneath. Data fills in as each poll returns more.

## Today

From top to bottom:

1. **Sky wash** behind the header (`skyTop` fading to `bg`).
2. **Header row:** the DayPager on the left (`‹ Today, Dec 14 ›`), the avatar button on the right (initial of the email, opens Settings). The SyncLine sits beneath it.
3. **Banner slot** (only when needed; see Connection states).
4. **Ring trio** in one surface. Three small ScoreRings, **Sleep · Recovery · Steps**, each with its value and label below. The Steps ring shows progress to the step goal (`count / goal`, capped visually at 100%), with the count as the value and "of 8,000" as the label. Tapping a ring opens Sleep, Recovery detail or Steps.
5. **Recovery insight:** the InsightBlock for recovery. Its title is the label ("Recovered") and its body is the `headline`. The "How this is calculated" disclosure is inline.
6. **Last night** (row group): bedtime to wake time ("11:42 PM to 7:06 AM"), time asleep (`value`), and a mini stage bar (a single stacked bar of the four stages). Tapping opens the Sleep tab.
7. **Vitals:** five MetricRows (resting HR, HRV, SpO2, breathing rate, skin temperature), each with a RangeBar and a verdict when out of range. Tapping opens Vital detail.
8. **Steps:** one MetricRow with today's count, a RangeBar against the typical range, and the distance in caption.

### Today states

| State | What the user sees |
|---|---|
| Loading | Skeleton of the rings, insight and rows. Rings show empty tracks. |
| No data for the day | Rings show "–" with reasons. Vitals rows show "No reading" in `textMuted`. A one-line note: "Nothing synced for Dec 13 yet. Your Fitbit syncs through the Google Health app." |
| Building baseline (first week) | Values show. Verdicts read "Learning your usual · 3 of 7 days". The recovery ring shows "–" with "Needs 7 days". |
| Network error | The last loaded content stays on screen. The SyncLine reads "Offline · showing data from 9:14 AM". A failed first load shows a centred inline message and a **Try again** button. |

## Recovery detail (pushed)

- **Header:** a large ScoreRing (200px) on the sky wash, centred with the date beneath. This is the one centred hero, and it is earned: the answer is the number.
- **InsightBlock:** the label, the headline, and the components shown expanded by default on this screen.
- **Recovery trend:** a SegmentedPill (1W 1M 3M 6M) and a TrendChart of `recovery_score` with its band.
- **Inputs:** HRV and resting HR MetricRows, which lead to Vital detail.

## Sleep tab

- **Header:** the DayPager (the night is the one ending on the selected day), the title "Sleep", and the time range in caption.
- **Answer:** the Sleep score number (`display`), its label, and the headline sentence.
- **Hypnogram**, full width.
- **Stage tiles** (2×2): Awake, REM, Light, Deep, each with duration, %, and a RangeBar against typical minutes. Classic sleeps show three tiles: Awake, Restless, Asleep.
- **Details** (row group): time in bed, time asleep against typical, efficiency, time to fall asleep.
- **"How this is calculated"** disclosure with the score components.
- **Trend:** a SegmentedPill and a TrendChart of `sleep_duration` with its band. A two-option toggle above the chart switches to `sleep_score`.

| State | What the user sees |
|---|---|
| No sleep | Empty hypnogram frame with "No sleep recorded for the night ending Dec 13." The trend still shows. |
| `processed: false` | The hypnogram area reads "Google is still working out your sleep stages. Check back soon." Totals show. |

## Vitals tab

- The title "Vitals". One sentence that summarises out-of-range vitals: "All five vitals are within your usual." or "HRV is below your usual. The others are within it."
- Five MetricRows, as on Today but larger, each with a 14-day sparkline under the RangeBar.
- **Vital detail (pushed):**
  - The value and unit in `display`, the verdict, and "Your usual: 54 to 61 bpm".
  - A SegmentedPill and TrendChart with the band.
  - For resting HR only, the day's intraday heart rate (from `/api/heart-rate`) as a thin line chart with a resting-HR reference line.
  - An "About this" paragraph (plain text, static per metric) explaining what the vital is and how Fitbit measures it. Example: "HRV is the variation between heartbeats, measured as RMSSD during sleep. Higher than your usual often means you're well recovered."

## Steps tab

- **DayPager**, then the count (`display`), "of 8,000", and the distance.
- **HourlyBars** for the day, with the "now" marker on today.
- **RangeBar:** today against the typical range.
- **Trend:** a SegmentedPill and TrendChart of `steps`, with a dashed goal line in `textMuted`.

## Settings (pushed from the avatar)

Sections as row groups:

- **Account:** email, server host, **Sign out**.
- **Fitbit:**
  - Connection status in words, plus last sync time.
  - **Sync now**.
  - **Reconnect**, shown when status is `needs_reauth` or the token expires within 24 h.
  - **Disconnect**. Its confirmation is inline (the row expands into "Keep my data" and "Delete my data too" plus Cancel), not a modal dialog.
- **Daily step goal:** a stepper (−/+ by 500, range 1,000 to 50,000) that saves on change with a 600 ms debounce.
- **Appearance:** a SegmentedPill with System, Light and Dark.
- **About:** version, open-source licence, "Scores explained" (links to `docs/scores.md`), source code link.

## Connection states (banner on Today and Settings)

| Status | Banner text | Action |
|---|---|---|
| `needs_reauth` | "Basal lost access to your Fitbit data. Reconnect to keep syncing." | Reconnect |
| `refresh_token_expires_at` within 24 h | "Your Google connection expires tomorrow. Reconnect to keep syncing." | Reconnect |
| `account_not_linked` | "Google Health isn't set up for this account. Sign in to the Google Health app, then reconnect." | Reconnect |
| `missing_scopes` not empty | "Basal can't read your {sleep / activity / health metrics}. Reconnect and allow it." | Reconnect |
| `last_sync_error` set | Not a banner. The SyncLine reads "Last sync failed · Retry". | Retry |
| `disconnected` | Not a banner. The app routes to Connect your Fitbit. | |

## Accessibility behaviour

- Every ring, RangeBar, chart and hypnogram has a `Semantics` label that states the value and the verdict. Charts expose a summary ("Resting heart rate, last 30 days, average 57, within your usual on 26 days").
- Touch targets are at least 44×44.
- Focus order follows the visual order.
- Verdicts are always text. Colour is never the only signal.
- At 200% text size, the ring trio wraps into a column and rows grow taller. Values never truncate.
- With reduced motion on, nothing animates.

## Formats

- **Durations:** `7h 12m`, `56m`.
- **Times:** follow the device's 12- or 24-hour setting.
- **Dates:** "Today", "Yesterday", then "Mon, Dec 8", then "Dec 8, 2025" for past years.
- **Numbers:** locale grouping (`8,412`).
- **Units:** HRV `ms`, HR `bpm`, SpO2 `%`, breathing `br/min`, skin temperature as a signed delta `+0.4 °C`.
