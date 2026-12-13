# Dev: `make dev-be` runs the backend on :3310. The Flutter app lives in mobile/.

.PHONY: dev-be test check build fmt e2e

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
