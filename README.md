# Basal

An open-source companion app for Fitbit and Pixel Watch data, for iOS and Android. It shows how you slept, how your body is coping and how much you moved, each compared with your own usual range. It is inspired by [Bevel](https://www.bevel.health/), which is iOS-only.

- **v1:** vitals (resting heart rate, HRV, SpO2, breathing rate, skin temperature), steps, sleep stages, and two transparent scores, Sleep and Recovery.
- **v2 (later):** calories, workouts, friends and more.

<p>
  <img src="docs/screenshots/light-today.png" width="250" alt="Today: Sleep, Recovery and Steps rings with the recovery sentence">
  <img src="docs/screenshots/dark-sleep.png" width="250" alt="Sleep: score, hypnogram and stage tiles in dark mode">
  <img src="docs/screenshots/light-recovery.png" width="250" alt="Recovery detail with the score's components">
</p>

Every screen in both themes is in [docs/screenshots](docs/screenshots). Regenerate them with `make screenshots`, which renders through `flutter test` with no emulator.

## Why

Google Health (formerly the Fitbit app) collects good data but makes it hard to read. Bevel reads it well but is iOS-only. Basal is open source, so you can use the hosted server or run your own.

## How it works

Your Fitbit syncs to the Google Health app as usual. The Basal server reads your data from the **Google Health API** and stores it in SQLite. The Flutter app reads only from your Basal server. Details are in [docs/architecture.md](docs/architecture.md).

| Part | Stack |
|---|---|
| `backend/` | Rust 2024, axum, SQLite. One binary (`basal`) behind Caddy |
| `mobile/` | Flutter (iOS and Android) |
| `deploy/` | Caddy, systemd and nightly backups for a VPS |

## Use it

- **Hosted:** sign in to the default server with the invite you received.
- **Self-host:** on a Debian or Ubuntu VPS, clone the repo and run `./deploy/setup.sh your.hostname --email you@example.com`. It installs Caddy and Rust, builds the server, sets up systemd and daily backups, and creates your account. First create your own Google Cloud OAuth client ([docs/google-health-setup.md](docs/google-health-setup.md)) and pass it as `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` in the environment. Step-by-step details are in [deploy/SETUP.md](deploy/SETUP.md). In the app, choose "Change" under the server and enter your address.

**Google limits.** All Google Health scopes are *Restricted*:

- An unverified OAuth client is limited to 100 users.
- While the client is in Testing status, users must reconnect every 7 days.
- A public paid instance needs Google's verification and security assessment.

## Develop

```bash
make dev-be     # backend on 127.0.0.1:3310
make test       # cargo test + flutter test
make check      # fmt, clippy -D warnings, dart format, flutter analyze
make e2e        # real backend + fake Google + the real Flutter app, end to end
make screenshots  # render every screen in both themes to docs/screenshots
make mobile-run SERVER_URL=https://your-host      # build, install and launch on a connected phone (logs attached)
make mobile-install SERVER_URL=https://your-host  # Android: release APK over adb, then exit
```

`SERVER_URL` is the server pre-filled on the sign-in screen and can be left out; users can change it in the app. Release builds accept only https servers. For a LAN dev backend, run `ADDR=0.0.0.0:3310 make dev-be` and `make mobile-run MODE=debug SERVER_URL=http://<lan-ip>:3310` (Android only). With several devices attached, add `DEVICE=<id>` from `flutter devices`.

## Docs

| Doc | What |
|---|---|
| [PRODUCT.md](PRODUCT.md) | Users, purpose, tone, design principles |
| [DESIGN.md](DESIGN.md) | Visual system: themes, colour tokens, typography, components, motion |
| [docs/ux.md](docs/ux.md) | Screens, states, interactions, copy |
| [docs/openapi.yaml](docs/openapi.yaml) | API contract (OpenAPI 3.1) |
| [docs/scores.md](docs/scores.md) | How baselines, Sleep score and Recovery score are calculated |
| [docs/architecture.md](docs/architecture.md) | OAuth flow, sync engine, data model, configuration |
| [CONTEXT.md](CONTEXT.md) | Glossary |

## Original idea

> - I recently bought a Fitbit from Google.
> - It connects seamlessly with the Google health app.
> - The issue is that the Google health App has a poor user interface and experience.
> - There exists a better alternative called bevel but it is only available on iOS.
> - Therefore I am thinking about creating my own open source alternative for both IOS and Android.
> - I will self-host the backend on my VPS.
> - Users will have the choice to either connect to my paid backend service or host their own backend infrastructure.
>
> Tech stack: rust + sqlite for backend, email + password auth for v1, flutter for mobile frontend.
