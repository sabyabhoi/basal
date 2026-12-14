# Basal app

The Flutter app (iOS and Android) for Basal. It talks only to a Basal server, over JSON with a bearer token. See `AGENTS.md` for the code layout and testing recipe.

## Run on a device

From the repo root, with a phone connected over USB or wireless debugging:

```bash
make mobile-run SERVER_URL=https://basal.example.com      # build, install, launch, attach logs
make mobile-install SERVER_URL=https://basal.example.com  # Android: release APK over adb, then exit
```

`make mobile-run` builds in release by default (`MODE=debug` or `MODE=profile` to change) and passes `SERVER_URL` as `--dart-define=DEFAULT_SERVER_URL`. Add `DEVICE=<id>` from `flutter devices` when several are attached. The plain Flutter equivalent is `cd mobile && flutter run --dart-define=DEFAULT_SERVER_URL=https://basal.example.com`.

`DEFAULT_SERVER_URL` is only the server pre-filled on the sign-in screen (default `https://basal.sabyabhoi.com`). Users can change it under the Sign in button ("Server: ... · Change"); the app checks `GET /api/healthz` before signing in and remembers the choice.

For a backend on your LAN (`make dev-be` listens on `127.0.0.1:3310`; bind it to your LAN address or tunnel it), use a debug build and enter `http://<your-computer-ip>:3310` as the server. The app accepts plain http only in debug builds; release builds require `https://` (except `localhost`, `127.0.0.1` and `::1`) and say "Use an https:// address." otherwise.

- **Android:** the debug manifest (`android/app/src/debug/AndroidManifest.xml`) allows cleartext; release builds do not. The emulator reaches your computer at `http://10.0.2.2:3310`.
- **iOS:** App Transport Security blocks plain http (the app ships no exception, so release builds can't be talked into one). Point a device at an https tunnel (for example `cloudflared` or `tailscale serve`), or the simulator at `http://localhost:3310`.

Release builds:

```bash
flutter build apk --release --dart-define=DEFAULT_SERVER_URL=https://basal.example.com
flutter build ipa --release --dart-define=DEFAULT_SERVER_URL=https://basal.example.com
```

The Android release build is signed with the debug key until a release signing config is added in `android/app/build.gradle.kts`. iOS needs a development team set in Xcode (`ios/Runner.xcworkspace`).

## Connecting Google Health (OAuth callback)

**Connect with Google** calls `POST /api/google/connect` and opens the consent page in the system browser (ASWebAuthenticationSession on iOS, Custom Tabs on Android) with `flutter_web_auth_2`. The server's callback redirects to `basal://oauth?status=pending&ticket=...` (or `status=error&reason=...`); the app then finishes the link with `POST /api/google/complete`.

- The callback scheme is **`basal`**. Android registers it on `com.linusu.flutter_web_auth_2.CallbackActivity` in `android/app/src/main/AndroidManifest.xml`. iOS needs no extra setup for a custom scheme with ASWebAuthenticationSession.
- First sign in to the Google Health app on the phone with the same Google account, or the server reports `account_not_linked`.

## Checks

```bash
dart format --set-exit-if-changed lib test test_e2e
flutter analyze
flutter test
make e2e   # from the repo root: real backend + fake Google + this app's test_e2e
```

## Licences

Instrument Sans (`assets/fonts/InstrumentSans.ttf`) is under the SIL Open Font License (`assets/fonts/OFL.txt`); it is listed on the in-app licences page. Icons are Phosphor (MIT), from the `phosphor_flutter` package.
