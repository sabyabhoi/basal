# Glossary

Use these terms exactly in code, UI copy, docs and tickets.

| Term | Meaning |
|---|---|
| **Server** | A Basal backend deployment, either the hosted one or a self-hosted one. The app signs in to one server at a time. |
| **Account** | An email and password on a server. Created by the server owner (`basal create-user`); there is no signup. |
| **Connection** | The link between an account and the user's Google Health (Fitbit) data, held as an encrypted refresh token. Status is one of `connected`, `disconnected`, `needs_reauth`, `account_not_linked` or `not_configured`. In UI copy it is "your Fitbit". |
| **Sync** | One run that copies recent Google Health data into the server's database. **Backfill** is the first sync after connecting, which imports 90 days. |
| **Day** | A civil calendar date in the user's timezone. "Today" is the device's date. |
| **Sleep** / **Main sleep** | A sleep session from Google Health. A sleep belongs to the day it ends on. The main sleep of a day is the one Google flags as main, otherwise the longest. |
| **Stage** | Part of a sleep: Awake, REM, Light or Deep. Older "classic" sleeps use Awake, Restless and Asleep. |
| **Vital** | One of five nightly or daily health signals: resting heart rate, HRV, SpO2, breathing rate, skin temperature. |
| **Typical range** | The user's usual band for a metric: mean ± 1 SD over the 30 days before the day in question, with at least 7 values. In UI copy: "your usual". |
| **Verdict** | How a value compares with its typical range: below, within or above usual, or no baseline yet. |
| **Score** | Basal's own 0–100 number: the **Sleep score** or the **Recovery score**. Every score can show its components ("How this is calculated"). |
| **Step goal** | The daily step target in settings (default 8,000). It drives the Steps ring. |
