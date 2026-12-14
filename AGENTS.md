# Basal

Basal is an open-source, Bevel-style companion app for Fitbit and Pixel Watch data. A Rust backend syncs the user's data from the Google Health API into SQLite. A Flutter app for iOS and Android shows sleep, vitals, steps, and two transparent scores (Sleep, Recovery). Users either use the author's hosted server or self-host the backend on a VPS. The structure follows `../template` and `../note-taking-app`.

## Where things are

- `PRODUCT.md`: users, purpose, tone, design principles. `DESIGN.md`: the visual system (colour, type, components, motion). Read both before touching UI.
- `docs/openapi.yaml`: **the API contract.** Backend and app both follow it. Change it first, then both sides.
- `docs/architecture.md`: OAuth flow, sync engine, data model, config. `docs/scores.md`: baseline and score formulas. `docs/ux.md`: screens, states and copy. `docs/google-health-setup.md`: the Google Cloud steps for self-hosters.
- `backend/`: axum and SQLite. **Read `backend/AGENTS.md` first.**
- `mobile/`: the Flutter app. **Read `mobile/AGENTS.md` first.** Never run an emulator, simulator or `flutter run`. The user runs the app on their own devices. Verify with `flutter analyze` and `flutter test`.
- `deploy/`: Caddy, systemd and backups (from the template). `deploy/setup.sh` sets up a fresh Debian or Ubuntu VPS in one run; `deploy/SETUP.md` describes the same steps by hand. Keep the two in step.
- `CONTEXT.md`: the domain glossary. Use its terms in code, UI copy and docs.

## Commands (repo root)

- `make dev-be`: run the backend.
- `make test`: cargo test and flutter test.
- `make check`: fmt, clippy `-D warnings`, dart format and flutter analyze.
- `make fmt`
- `make e2e`: the full stack end to end (see Tests below).
- `make mobile-run` / `make mobile-install`: for the user, on their own phone. Agents never run them.

`make check` and `make test` must pass before every commit.

## Rules

- **Scope (v1):** vitals (resting HR, HRV, SpO2, breathing rate, skin temperature), steps, sleep, and the Sleep and Recovery scores. Calories, nutrition, workouts, friends, AI coaching, webhooks, offline mode and a web UI are v2. Do not build them.
- **Data:** synced rows mirror Google Health. Scores and baselines are derived on read and never stored.
- **Secrets:** never log tokens, cookies, passwords or OAuth codes. Google tokens are encrypted at rest.
- **Tests:**
  - Backend: integration tests through `test_util::test_app()`, with Google stubbed behind the `HealthApi` trait.
  - App: widget tests that pump the real `App` against `test/support/fake_server.dart`.
  - End to end: `make e2e` runs the real backend against a fake Google server (`backend/examples/fake_google.rs`) and drives the real Flutter `App` through sign in, connect, sync and reading Today (`mobile/test_e2e/`, run under `flutter test` with real networking, no emulator). It must pass before a release.
- **Copy:** follow `DESIGN.md` §9. Calm, plain, compared with the user's own baseline, no emoji, no em dashes.
- **Git:** commit on `master` at each milestone, with small focused commits. One integration owner commits while parallel workers run, so no two agents write to git at once.
