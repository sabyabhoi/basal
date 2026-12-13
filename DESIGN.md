# Design

The visual system for Basal. Strategy and tone live in `PRODUCT.md`. Screens, flows, states and copy are in `docs/ux.md`. Every value below is implemented once, in `mobile/lib/ui/theme/`, and must be read from there, never hard-coded in a widget.

## 1. Visual theme

**The baseline band.** Basal is named after basal (resting) rates. Its one signature idea is that every number sits next to the user's own typical range. That range is always drawn the same way: a soft band in the metric's colour at low opacity. It appears as a band behind trend lines, as a track segment on range bars, and as a tick on score rings. If a screen shows a number and no band, the number needs a reason to stand alone.

**Mood.** A calm instrument under an open sky. In light mode the top of Today has a pale morning-sky wash. In dark mode the same wash is a dusk indigo. Below it, surfaces are quiet, cool and almost colourless, so the data colours carry the meaning. This takes Bevel's sky header and soft rings, and leaves behind its illustrations, emoji and coaching voice.

**Theme.** Light and dark get equal care. The scene: *a Fitbit owner checking last night's sleep in a dim bedroom at 6:30am, and again glancing at steps outdoors at noon.* One moment forces dark and the other forces light, so the app follows the system setting, with an override in Settings (System, Light, Dark). No screen flips theme on its own. Sleep is not forced dark.

**Register:** product. Familiar navigation and controls. Delight is saved for a few moments: the ring sweep, the sky wash, the band.

## 2. Colour

Strategy: **Restrained** UI (tinted neutrals and one accent used under 10% of the surface) plus a **Full-palette data layer**: four metric colours and four sleep-stage colours, each with one fixed meaning. Neutrals are tinted toward hue 250–260 (a cool sky). There is no pure black or white anywhere.

Tokens are written in OKLCH, the source of truth. The hex values are their sRGB conversions for Flutter. Contrast is measured against `surface`.

| Token | Light | Dark | Use |
|---|---|---|---|
| `bg` | `oklch(0.975 0.006 250)` `#F4F7FB` | `oklch(0.17 0.02 260)` `#0A1018` | Screen background |
| `surface` | `oklch(0.995 0.003 250)` `#FCFEFF` | `oklch(0.215 0.022 260)` `#131A24` | Grouped content, sheets, nav bar |
| `sunken` | `oklch(0.945 0.008 250)` `#E9EDF2` | `oklch(0.14 0.018 260)` `#050911` | Segmented-control track, ring track, input fill, skeletons |
| `border` | `oklch(0.90 0.01 250)` `#D9DFE5` | `oklch(0.30 0.02 260)` `#282E38` | Hairlines (1px), dividers, input outline |
| `text` | `oklch(0.22 0.015 255)` `#161B22` | `oklch(0.95 0.006 250)` `#EBEFF2` | Primary text, primary button fill (17:1 / 15:1) |
| `textMuted` | `oklch(0.48 0.015 255)` `#585E66` | `oklch(0.73 0.015 255)` `#A2A8B1` | Labels, secondary text (6.5:1 / 7.3:1) |
| `textFaint` | `oklch(0.60 0.012 255)` `#7B8187` | `oklch(0.60 0.015 255)` `#7A8189` | Axis labels and timestamps only, never body (3.9:1 / 4.4:1) |
| `accent` | `oklch(0.50 0.13 250)` `#1666AA` | `oklch(0.78 0.10 245)` `#7FBEF3` | Links, focus ring, selected tab icon, the "now" marker (5.9:1 / 8.8:1) |
| `attention` | `oklch(0.58 0.13 65)` `#AE6700` | `oklch(0.80 0.13 75)` `#EEB154` | The out-of-range marker dot and ▲/▼ glyph, next to a text verdict |
| `error` | `oklch(0.53 0.17 25)` `#BA3535` | `oklch(0.72 0.15 25)` `#F47B74` | Form errors, failed sync. Never used for a health value |
| `skyTop` | `oklch(0.90 0.035 235)` `#C9E2F2` | `oklch(0.27 0.05 280)` `#22233E` | Top stop of the Today sky wash; fades to `bg` over 320px |

### Metric colours (data only, never chrome)

| Token | Light | Dark | Meaning |
|---|---|---|---|
| `sleep` | `oklch(0.52 0.15 290)` `#6A55B8` | `oklch(0.72 0.13 290)` `#A495F0` | Sleep score, sleep duration |
| `recovery` | `oklch(0.56 0.13 155)` `#1A8A51` | `oklch(0.76 0.14 155)` `#5CCB89` | Recovery score |
| `steps` | `oklch(0.60 0.15 55)` `#C26300` | `oklch(0.78 0.14 60)` `#F8A052` | Steps, distance |
| `vitals` | `oklch(0.58 0.17 15)` `#CA4459` | `oklch(0.72 0.14 15)` `#EF7D88` | Heart rate, resting HR, HRV, SpO2, breathing rate, skin temperature |

### Sleep stages

Lightness falls as sleep deepens (Awake lightest, Deep darkest), and the hypnogram also places each stage in its own row. Stage is therefore readable without hue, which keeps it safe for colour-blind users.

| Token | Light | Dark |
|---|---|---|
| `stageAwake` | `oklch(0.65 0.14 50)` `#D17236` | `oklch(0.80 0.11 55)` `#F5AB77` |
| `stageRem` | `oklch(0.61 0.11 225)` `#1990B5` | `oklch(0.80 0.10 220)` `#6CCDEA` |
| `stageLight` | `oklch(0.54 0.14 260)` `#3B6CBF` | `oklch(0.68 0.12 255)` `#639BE1` |
| `stageDeep` | `oklch(0.42 0.15 285)` `#483A9A` | `oklch(0.58 0.15 290)` `#7B67CC` |

Classic (stage-less) Fitbit sleep uses `stageAwake` for Awake, `stageLight` for Restless and `stageDeep` for Asleep.

### Colour rules

- **Baseline band** = the metric colour at 14% opacity (light) or 18% (dark). Its edges have no stroke.
- **Within range looks calm.** A value inside its band is shown in `text` with no marker. Outside it gets an `attention` dot, a ▲ or ▼ glyph and a text verdict ("Above usual"). Health values are never shown in red or green; the words carry the meaning.
- Metric colours appear only in graphics (rings, lines, bars, bands, stage blocks) and in the small icon next to a metric label. Never as text colour for body copy, and never as a button fill.
- Selected state on segmented pills: a `surface` thumb on a `sunken` track with `text` label. In charts the selected point gets a 2px `surface` outline ring.

## 3. Typography

**One family: Instrument Sans** (variable: `wght` 400–700, `wdth` 75–100; SIL Open Font License; bundled at `mobile/assets/fonts/InstrumentSans.ttf`). It is plain and engineered without feeling clinical. It has true tabular figures, so numbers do not shift as they update. The width axis gives a slightly narrower cut for dense axis labels without a second family.

Why not others: Inter and system fonts are the reflex choice; Geist has become the reflex "not Inter" choice. Hanken Grotesk has no `tnum`. Serif display is wrong for a data instrument.

| Role | Size / line (logical px) | Weight | Width | Features | Use |
|---|---|---|---|---|---|
| `display` | 56 / 60 | 500 | 100 | `tnum`, tracking −1.5% | The number inside a hero ring, hero values on detail screens |
| `headline` | 28 / 34 | 600 | 100 | tracking −0.5% | Screen titles |
| `title` | 20 / 26 | 600 | 100 | | Section headings |
| `value` | 22 / 28 | 600 | 100 | `tnum` | Metric values in rows and tiles |
| `bodyLarge` | 17 / 24 | 400 | 100 | | The insight sentence under a score |
| `body` | 15 / 22 | 400 | 100 | | Running text, list rows |
| `label` | 13 / 18 | 500 | 100 | | Metric names, chip and button labels |
| `caption` | 12 / 16 | 500 | 92 | `tnum` | Axis labels, timestamps, units, legends |

- Steps sit about 1.2× apart (product ratio). The display step jumps on purpose: the answer comes first.
- Units are set in `caption` after a `value` and baseline-aligned: `58` `bpm`.
- Prose (insight sentences, explanations) is capped at 60 characters per line on wide screens.
- No all-caps eyebrows. Section headings are sentence case.
- **Text scaling:** layouts must work up to 200% system text size. Ring numerals scale down to fit their ring (`FittedBox`), rows wrap rather than truncate values, and only labels may ellipsize.

## 4. Space, shape, elevation

- **Spacing scale (4pt):** 4, 8, 12, 16, 20, 24, 32, 48. Screen side padding is 20. Space between sections is 32. Inside a group it is 12–16. The rhythm varies on purpose: tight inside a group, open between groups.
- **Shape lock:**
  - Grouped surfaces and sheets: **20** radius (sheet top corners 28).
  - Interactive controls (buttons, segmented pills, chips, the day pager): **full pill**.
  - Text inputs: **14**.
  - Chart bars: **4** at the top. Hypnogram stage blocks: **3**.
  
  No other radii.
- **Containers:** a surface groups content only when the group is a real unit (the ring trio, a list of vitals rows). Rows inside a surface are split by hairline dividers, never by nested surfaces. Charts sit directly on `bg` with no box.
- **Elevation:**
  - Light: surfaces use a tinted two-layer shadow, `0 1 2 text@4%` and `0 8 24 text@5%`.
  - Dark: no shadows; surfaces stand out by lightness step only.
  - Bottom sheets add `0 -8 32 text@8%` in light.

## 5. Iconography

**Phosphor**, *Regular* weight everywhere (*Fill* only for the selected bottom-nav icon and the ▲/▼ verdict carets), at 20px in rows and 24px in navigation. No emoji anywhere, and no hand-drawn icon paths. `phosphor_flutter` 2.1.0 does not compile on Flutter 3.50 (its icon class extends the now-final `IconData`). The app depends on it only for its icon fonts and declares the code points it uses in `mobile/lib/ui/theme/icons.dart`. Add new icons there.

| Concept | Phosphor icon |
|---|---|
| Today | `house` |
| Sleep | `moon-stars` |
| Vitals | `heartbeat` |
| Steps | `sneaker-move` |
| Recovery | `battery-medium` |
| Resting HR | `heart` |
| HRV | `wave-sine` |
| SpO2 | `drop` |
| Breathing rate | `wind` |
| Skin temperature | `thermometer-simple` |
| Settings | `gear-six` |
| Sync | `arrows-clockwise` |
| Info | `info` |

## 6. Components

Each component has all its states (default, pressed, focused, disabled, loading, empty, error) built and covered by a widget test.

- **ScoreRing.** A 270° arc that opens at the bottom.
  - Track (the `track` token, shared with RangeBar and the future-hour stubs): `sunken` in light, `border` in dark. A hero ring drawn on the sky wash uses `border` in both themes, because `sunken` disappears against the wash. Stroke 8 on a 72px small ring and 14 on a 200px hero ring.
  - Fill: the metric colour with round caps. A tick marks the user's 30-day average score: the band idea in ring form. It is 3px wide, `textMuted`, and 2px longer than the stroke is wide.
  - Small rings (the Today trio): value in `value` and label in `label` `textMuted`, both **below** the ring, because "8,412" does not fit inside 72px. Hero ring: value in `display` inside the ring, label below it.
  - No value: an empty track, with "–" on the value line and a reason line ("Needs 7 nights", "No sleep recorded").
  - Semantics: "Recovery 72 of 100, Recovered".
- **RangeBar** (signature). A thin 6px `track`. The baseline band is drawn as a segment in the metric colour at band opacity, and the current value as a 10px dot. In a MetricRow it spans the label column, under the label.
  - In range: the dot is filled `text`.
  - Out of range: the dot is filled `attention`, with a `surface` 2px ring.
  - The track spans from the lowest to the highest value seen in the last 90 days.
  - Semantics: "58 bpm, within your usual 54 to 61".
- **MetricRow.** Icon (metric colour) · label · value + unit · RangeBar beneath the label · chevron. Out-of-range rows add the verdict text in `label` weight 600 next to the value. Min height 64, and the whole row is the tap target.
- **TrendChart.** Drawn with CustomPainter.
  - Line: 2px in the metric colour, with 4px point dots when there are 31 points or fewer.
  - Baseline band: a rolling band behind the line.
  - Period average: a dashed `textMuted` line with an "Avg 58" pill label.
  - Axes: `caption` + `textFaint`, horizontal grid lines only, in `border`.
  - Interaction: tap or drag to select a point. That point gets a callout above the chart (value, date, verdict), and the header updates.
  - Gaps: missing days break the line; no interpolation.
- **Hypnogram.** Four rows from top to bottom: Awake, REM, Light, Deep. Each segment is a block in its stage colour with 3px corner radius, with 1px vertical connectors in `border`. Bed and wake times are captions at the two ends, with `moon` and `sun-horizon` glyphs. Tapping a stage tile below the chart highlights that stage's blocks and dims the others to 30%.
- **StageTile.** Stage name (`label`, `textMuted`) · duration (`value`) · percentage (`caption`, in stage colour) · a small RangeBar against the user's typical minutes for that stage. Shown in a 2×2 grid.
- **HourlyBars.** 24 bars, 4px top radius, in the metric colour. Hours after now are drawn as `sunken` stubs. The current hour gets an `accent` "now" tick under the axis.
- **SegmentedPill.** A track holding period options (`1W 1M 3M 6M`). The thumb slides in 200ms.
- **DayPager.** `‹  Today, Dec 14 ▾  ›`. The chevrons are 44px pill buttons, and the centre opens a date picker. The forward chevron is disabled on today.
- **InsightBlock.**
  - The headline verdict in `title` ("Recovered").
  - A plain-language sentence in `bodyLarge`, built from the score's components by the server.
  - A disclosure, "How this is calculated", that expands inline (no modal) into the component rows with their weights and inputs.
- **SyncLine.** One `caption` line under the Today header: "Synced 12 min ago", "Syncing…" (with a rotating `arrows-clockwise` icon, static under reduced motion), "Last sync failed · Retry".
- **Banner.** Inline at the top of the content (no modal, no toast) for states that persist: Fitbit not connected, reconnect needed, Google account not linked to Google Health. It is a `surface` panel with a 1px `border`, an icon, one sentence and one action.
- **Buttons.**
  - Primary: pill filled with `text`, label in `surface`, 52 tall.
  - Secondary: `sunken` fill, `text` label.
  - Text button: `accent` label.
  - Pressed: scale to 0.98 over 100ms.
  - Disabled: 40% opacity.
  - Loading: the label is replaced by a 3-dot pulse at the same width.
- **TextField.** `sunken` fill, 14 radius, a 1px `border` outline that becomes 2px `accent` on focus. The label sits above the field. Errors show below it in `error` with a `warning-circle` icon.
- **Skeleton.** `sunken` shapes that match the final layout (ring outlines, row blocks, chart rectangle), with a slow 1.2s opacity pulse that is static under reduced motion. No spinners in content.

## 7. Layout

- Phone-first, single column, max content width 600 (centred on tablets).
- **Navigation:** a bottom `NavigationBar` with four destinations: Today, Sleep, Vitals, Steps. It sits on `surface` with a top hairline, and the selected icon fills. Settings opens from the avatar button in the Today header. Detail screens are pushed routes with a back button.
- **Today:** the sky wash and header first, then the ring trio surface, the last-night summary, the vitals list, and the steps row. Full specs are in `docs/ux.md`.

## 8. Motion

- **Durations:** 200ms for state changes (pill thumb, tab switch, disclosure), 600ms for the ring sweep and chart draw-in when a screen first loads data.
- **Easing:** ease-out-quart `Cubic(0.25, 1, 0.5, 1)` for everything. No bounce or spring overshoot.
- **What moves:**
  - Ring fills sweep from 0 to their value.
  - Trend lines draw left to right.
  - Data switching between periods cross-fades over 200ms.
  
  Nothing loops except the syncing icon and skeleton pulse.
- **Reduced motion** (`MediaQuery.disableAnimations`): every sweep, draw-in, pulse and rotation renders in its final state at once.
- Pull-to-refresh on Today, Sleep, Vitals and Steps triggers a sync (`POST /api/sync`) and then reloads.

## 9. Voice (visual copy rules)

- Sentence case everywhere. Numbers come first ("58 bpm", not "Resting heart rate is 58").
- Compare with the user, not the population: "3 bpm below your usual."
- No exclamation marks, emoji, em dashes or praise words ("Great job").
- Missing data is stated plainly: "No sleep recorded for Dec 13." "Your Fitbit last synced 2 days ago."
