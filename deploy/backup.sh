#!/usr/bin/env bash
# Online SQLite backup: safe while the server is running (uses SQLite's backup
# API, not cp). Writes a timestamped copy, verifies it, keeps the newest $KEEP.
# DATABASE_PATH comes from ~/.basal.env under systemd.
set -euo pipefail

DB="${DATABASE_PATH:-/var/lib/basal/basal.db}"
DEST_DIR="${BACKUP_DIR:-/var/backups/basal}"
KEEP="${KEEP:-14}"

[[ -f "$DB" ]] || { echo "backup: database not found: $DB" >&2; exit 1; }
mkdir -p "$DEST_DIR"

DEST="$DEST_DIR/basal-$(date -u +%Y%m%dT%H%M%SZ).db"
# Two runs in the same second would clobber (and, on failure, delete) a good backup.
[[ ! -e "$DEST" ]] || { echo "backup: already exists: $DEST" >&2; exit 1; }
# Never leave an unverified copy (or its sidecars) around.
verified=0
trap '((verified)) || rm -f "$DEST" "$DEST-wal" "$DEST-shm"' EXIT
sqlite3 "$DB" ".backup '$DEST'"

# The copy inherits WAL mode. Make it a single self-contained file; SQLite
# leaves an empty -shm behind after the switch, which is safe to remove
# because nothing else has the copy open.
sqlite3 "$DEST" 'PRAGMA journal_mode=DELETE;' > /dev/null
rm -f "$DEST-wal" "$DEST-shm"
result="$(sqlite3 "$DEST" 'PRAGMA integrity_check;')"
if [[ "$result" != "ok" ]]; then
  echo "backup: integrity_check failed for $DEST: $result" >&2
  exit 1
fi
# shellcheck disable=SC2034  # read by the EXIT trap
verified=1
echo "backup: $DEST ($result)"

# Prune only after a verified backup. Names sort chronologically (UTC stamp).
files=("$DEST_DIR"/basal-*.db)
for ((i = 0; i < ${#files[@]} - KEEP; i++)); do
  rm -f -- "${files[i]}"
done
