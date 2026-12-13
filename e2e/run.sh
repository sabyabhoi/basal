#!/usr/bin/env bash
# End-to-end run: fake Google (127.0.0.1:3399) + the real backend (127.0.0.1:3398) with a temp
# database, then the Flutter e2e tests in mobile/test_e2e against it. Test/dev only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAKE_ADDR=127.0.0.1:3399
SERVER_ADDR=127.0.0.1:3398
EMAIL=e2e@basal.test
PASSWORD=e2e-password-123
TMP="$(mktemp -d)"
PIDS=()

cleanup() {
  for pid in "${PIDS[@]:-}"; do
    [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

cd "$ROOT/backend"
cargo build --bin basal --example fake_google
BIN="$ROOT/backend/target/debug/basal"
FAKE="$ROOT/backend/target/debug/examples/fake_google"

export DATABASE_PATH="$TMP/basal.db"
export ADDR="$SERVER_ADDR"
export COOKIE_SECURE=false
export PUBLIC_URL="http://$SERVER_ADDR"
export GOOGLE_CLIENT_ID=e2e-client
export GOOGLE_CLIENT_SECRET=e2e-secret
TOKEN_ENCRYPTION_KEY="$(openssl rand -base64 32)"
export TOKEN_ENCRYPTION_KEY
export GOOGLE_AUTH_URL="http://$FAKE_ADDR/o/oauth2/v2/auth"
export GOOGLE_TOKEN_URL="http://$FAKE_ADDR/token"
export GOOGLE_REVOKE_URL="http://$FAKE_ADDR/revoke"
export GOOGLE_API_BASE="http://$FAKE_ADDR/v4"
export RUST_LOG="${RUST_LOG:-info}"

"$FAKE" --addr "$FAKE_ADDR" >"$TMP/fake_google.log" 2>&1 &
PIDS+=($!)
"$BIN" >"$TMP/basal.log" 2>&1 &
PIDS+=($!)

for _ in $(seq 1 100); do
  if curl -fsS "http://$SERVER_ADDR/api/healthz" >/dev/null 2>&1 &&
    curl -s -o /dev/null "http://$FAKE_ADDR/revoke" -X POST; then
    break
  fi
  sleep 0.1
done
curl -fsS "http://$SERVER_ADDR/api/healthz" >/dev/null || {
  echo "backend did not start; log:" >&2
  cat "$TMP/basal.log" >&2
  exit 1
}

printf '%s\n' "$PASSWORD" | "$BIN" create-user "$EMAIL" --password-stdin
echo "backend on http://$SERVER_ADDR (fake google on http://$FAKE_ADDR), user $EMAIL"

if ! compgen -G "$ROOT/mobile/test_e2e/*_test.dart" >/dev/null; then
  echo "mobile/test_e2e has no *_test.dart yet; backend part OK, skipping the Flutter e2e tests."
  exit 0
fi

cd "$ROOT/mobile"
flutter test test_e2e \
  --dart-define=E2E_SERVER_URL="http://$SERVER_ADDR" \
  --dart-define=E2E_EMAIL="$EMAIL" \
  --dart-define=E2E_PASSWORD="$PASSWORD"
