# Dev: `make dev-be` runs the backend on :3310. The Flutter app lives in mobile/.

.PHONY: dev-be test check build fmt e2e mobile-run mobile-install mobile-guard

# COOKIE_SECURE=false: the dev server is plain http, where some browsers (Safari) refuse Secure cookies.
dev-be:
	cd backend && COOKIE_SECURE=false cargo run

test:
	cd backend && cargo test
	cd mobile && flutter test

check:
	cd backend && cargo fmt --check && cargo clippy --all-targets -- -D warnings
	cd mobile && dart format --set-exit-if-changed lib test && flutter analyze

fmt:
	cd backend && cargo fmt
	cd mobile && dart format lib test

build:
	cd backend && cargo build --release --locked

# Fake Google + real backend + Flutter e2e tests (mobile/test_e2e). See e2e/run.sh.
e2e:
	./e2e/run.sh

# Every screen in light and dark (plus 200% text) from widget tests, no emulator.
# Writes docs/screenshots/<theme>-<screen>.png (390x844 at 3x). See mobile/test_screenshots.
.PHONY: screenshots
screenshots:
	cd mobile && flutter test test_screenshots

# Phone over USB or wireless (Android or iPhone): make mobile-run SERVER_URL=https://your-host
# SERVER_URL is the server pre-filled on sign-in (DEFAULT_SERVER_URL); omit it to keep the built-in
# default. Users can still change it in the app. Release builds accept only https servers.
# Debug against a LAN dev backend (Android only; iOS blocks plain http). Start the backend on
# all interfaces so the phone can reach it: ADDR=0.0.0.0:3310 make dev-be, then
#   make mobile-run MODE=debug SERVER_URL=http://<lan-ip>:3310
# Several devices connected? Pick one: DEVICE=<id from `flutter devices`>.
SERVER_URL ?=
MODE ?= release
DEVICE ?=
MOBILE_FLAGS = $(if $(SERVER_URL),--dart-define=DEFAULT_SERVER_URL=$(SERVER_URL))

mobile-guard:
	@case "$(MODE)" in release|profile|debug) ;; *) echo "MODE must be release, profile or debug"; exit 1 ;; esac
	@case "$(MODE):$(SERVER_URL)" in release:http://*|profile:http://*) \
	  echo "Release builds refuse plain http servers. Use https://, or MODE=debug for a LAN backend."; exit 1 ;; esac

# Build, install and launch on the connected phone; stays attached for logs (q to quit).
mobile-run: mobile-guard
	cd mobile && flutter pub get && flutter run --$(MODE) $(if $(DEVICE),-d $(DEVICE)) $(MOBILE_FLAGS)

# Android: build the release APK, install it over adb and launch it, then exit (no log attach).
mobile-install: override MODE = release
mobile-install: mobile-guard
	cd mobile && flutter pub get && flutter build apk --release $(MOBILE_FLAGS)
	adb $(if $(DEVICE),-s $(DEVICE)) install -r mobile/build/app/outputs/flutter-apk/app-release.apk
	adb $(if $(DEVICE),-s $(DEVICE)) shell monkey -p com.sabyabhoi.basal -c android.intent.category.LAUNCHER 1
