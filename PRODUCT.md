# Product

## Register

product

## Users

People who wear a Fitbit or Pixel Watch and find the Google Health app hard to read. They want to know three things fast: how they slept, how their body is coping (vitals and recovery), and how much they moved. The first user is the author, on both Android and iOS.

Users connect in one of two ways. They use the author's paid hosted backend, or they run their own backend on a VPS. Self-hosters are technical. Hosted users are not, so connecting must not need any knowledge of servers.

They use the app in two moments, about equally often:

- In bed in the morning, still groggy and often in a dim room, checking last night's sleep and today's recovery.
- During the day, a two-second glance at steps or a vital, often outdoors in daylight.

## Product Purpose

Basal is an open-source companion for Fitbit data. It reads the user's data from the Google Health API, keeps it on a backend the user trusts, and shows it plainly. It compares each number with the user's own baseline, not with population averages.

The v1 scope is vitals (resting heart rate, HRV, SpO2, breathing rate, skin temperature), steps, sleep, and two transparent scores: Sleep and Recovery. Calories, nutrition, workouts, friends and AI coaching are for v2.

Success: the user stops opening the Google Health app. Each morning they understand last night and today in one screen, without any tapping.

## Brand Personality

Calm, plain, honest.

The tone is a quiet instrument, not a coach. Copy states facts in relation to the user's baseline ("HRV is 12% above your usual"), never cheerleads, and never uses emoji. When data is missing or stale, the app says so directly. Each score can explain how it was calculated. The user should feel informed and settled, never judged or pushed.

## Anti-references

- **The Google Health / Fitbit app.** Cluttered tile walls, upsell banners, trends hidden three taps deep, and numbers that come with no context.
- **Crypto and neon dashboards.** Near-black backgrounds with neon glows, gradients and glassy cards.
- **Gamified fitness.** No badges, streak flames, confetti or medals. (This was not chosen as an anti-reference, but it conflicts with "calm, plain, honest".)

The positive reference is Bevel: score rings, soft surfaces, a sky-like header, and "typical range" bands on charts. Take its clarity, not its pixels.

## Design Principles

1. **Your baseline, not the average.** Show every number with the user's own typical range. A number without context is noise.
2. **Answer before detail.** Each screen opens with its answer (a score, a sentence, a range verdict). Charts and breakdowns come below, for the user who wants them.
3. **Show the working.** Scores have a published formula and a "how this is calculated" view. Never invent precision the data does not have.
4. **Quiet by default.** Colour and motion show state (in range, out of range, syncing), never decoration. A normal day should look calm.
5. **Honest about data.** Missing nights, stale syncs and a disconnected Fitbit are first-class states with plain words, not blank charts.

## Accessibility & Inclusion

- WCAG 2.2 AA: 4.5:1 for body text, 3:1 for large text and for meaningful graphics such as rings, chart lines and range bands.
- Safe for colour-blind users. State is never shown by colour alone. Range verdicts always have a text label ("Below usual"), and sleep stages have labels and positions, not hue only.
- Respect the system text size up to 200% without clipping. Respect reduced motion: no ring sweeps or chart draw-ins when it is on.
- Equal care for light and dark themes. Follow the system setting by default, with a manual override.
- Screen readers: each ring and chart has a semantic label that states its value and verdict.
