#!/usr/bin/env bash
# Deploy: pull, build the Rust server, restart basal. The server is JSON-only
# (/api); the Flutter app is built and shipped separately.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$(pwd)"

git pull --ff-only

cd "$REPO_ROOT/backend"
cargo build --release --locked

sudo systemctl restart basal
systemctl status basal --no-pager | head -10
