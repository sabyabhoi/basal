#!/usr/bin/env bash
# One-shot setup of a self-hosted Basal server on a Debian 12+ or Ubuntu 22.04+ VPS.
# Safe to run again: it keeps your config and only fills in what is missing.
#
#   ./deploy/setup.sh basal.example.com [--email you@example.com]
#
#   basal.example.com  The hostname Caddy serves. Point its DNS A record at this box first so
#                      Caddy can fetch a certificate. On a re-run it may be omitted to keep the
#                      hostname from the last run.
#   --email            Also create your account (asks for the password, without echo).
#
# Google Health (docs/google-health-setup.md) needs an OAuth client. Pass it through the
# environment, never as arguments (arguments end up in shell history and `ps`):
#
#   GOOGLE_CLIENT_ID=123-abc.apps.googleusercontent.com GOOGLE_CLIENT_SECRET=... \
#     ./deploy/setup.sh basal.example.com
#
# Without them, an interactive run asks (leave blank to skip). A server without Google runs
# fine; the app then says "not configured" until you re-run with the client.
#
# Run it from the cloned repo as your normal user, not root. It asks for sudo when needed.
set -euo pipefail

ENV_FILE="$HOME/.basal.env"
CADDY_SITE=/etc/caddy/sites/basal.caddyfile
BACKUP_DIR=/var/backups/basal
GOOGLE_KEYS=(GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET PUBLIC_URL TOKEN_ENCRYPTION_KEY)

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'setup.sh: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; }

# Value of an active KEY=value line in the env file (last one wins, as in systemd).
env_get() {
  [[ -f "$ENV_FILE" ]] || return 0
  awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { printf "%s", v }' "$ENV_FILE"
}

# Set KEY=value in the env file: replaces the first active or commented-out (`# KEY=`) line,
# drops any later duplicates, appends when absent. Keeps the file's mode (600).
env_set() {
  local tmp
  tmp="$(mktemp)"
  KEY="$1" VAL="$2" awk '
    BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
    index($0, k "=") == 1 || index($0, "# " k "=") == 1 || index($0, "#" k "=") == 1 {
      if (!done) { print k "=" v; done = 1 }
      next
    }
    { print }
    END { if (!done) print k "=" v }
  ' "$ENV_FILE" > "$tmp"
  cat "$tmp" > "$ENV_FILE"
  rm -f "$tmp"
}

valid_hostname() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; }

# The repo's Caddyfile with its first line (`<hostname> {`) set to $1.
render_caddyfile() { sed "1s/^[^ ]* {/$1 {/" "$REPO/deploy/basal.caddyfile"; }

# A systemd unit from deploy/ with its placeholders filled in.
render_unit() {
  sed "s|REPLACE_WITH_YOUR_USER|$RUN_USER|g; s|REPO_PATH|$REPO|g; s|HOME_DIR|$HOME|g" "$REPO/deploy/$1"
}

# Fill in the four Google variables, all or none (the server refuses to start with a partial
# set). Prompts for a missing client ID or secret when stdin is a terminal.
configure_google() {
  local id secret key active=0 k
  id="${GOOGLE_CLIENT_ID:-$(env_get GOOGLE_CLIENT_ID)}"
  secret="${GOOGLE_CLIENT_SECRET:-$(env_get GOOGLE_CLIENT_SECRET)}"

  if [[ ( -z "$id" || -z "$secret" ) && -t 0 ]]; then
    echo "Google Health OAuth client (docs/google-health-setup.md). Leave blank to skip."
    echo "Its authorized redirect URI must be: https://$DOMAIN/api/google/callback"
    [[ -n "$id" ]] || read -rp "  Client ID: " id
    if [[ -n "$id" && -z "$secret" ]]; then
      read -rsp "  Client secret: " secret
      echo
    fi
  fi

  if [[ -n "$id" && -n "$secret" ]]; then
    [[ "$id" == *.apps.googleusercontent.com ]] ||
      echo "WARNING: '$id' does not look like a Google OAuth client ID." >&2
    # Never rotate an existing key: every stored Google token would become unreadable.
    key="$(env_get TOKEN_ENCRYPTION_KEY)"
    [[ -n "$key" ]] || key="$(openssl rand -base64 32)"
    env_set GOOGLE_CLIENT_ID "$id"
    env_set GOOGLE_CLIENT_SECRET "$secret"
    env_set PUBLIC_URL "https://$DOMAIN"
    env_set TOKEN_ENCRYPTION_KEY "$key"
    GOOGLE_STATE="configured (redirect URI https://$DOMAIN/api/google/callback)"
    return
  fi

  for k in "${GOOGLE_KEYS[@]}"; do [[ -z "$(env_get "$k")" ]] || active=$((active + 1)); done
  ((active == 0)) ||
    die "$ENV_FILE sets only some of ${GOOGLE_KEYS[*]}; the server will not start. Set all four or remove them."
  GOOGLE_STATE="skipped (re-run with GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET to enable)"
}

main() {
  local email="" email_failed="" arg addr db_path i
  DOMAIN=""
  while (($#)); do
    arg="$1"
    shift
    case "$arg" in
      -h | --help) usage; exit 0 ;;
      --email) (($#)) || die "--email needs an address"; email="$1"; shift ;;
      --email=*) email="${arg#--email=}" ;;
      -*) die "unknown option: $arg (see --help)" ;;
      *) [[ -z "$DOMAIN" ]] || die "only one hostname, got '$DOMAIN' and '$arg'"; DOMAIN="$arg" ;;
    esac
  done

  REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  RUN_USER="$(id -un)"
  ((EUID != 0)) || die "run this as your normal user, not root (the service runs as that user)."
  [[ -f "$REPO/backend/Cargo.toml" ]] || die "run this from a clone of the Basal repo."
  if ! command -v apt-get > /dev/null || ! command -v systemctl > /dev/null; then
    die "this script is for Debian or Ubuntu with systemd."
  fi

  if [[ -z "$DOMAIN" && -f "$CADDY_SITE" ]]; then
    DOMAIN="$(awk 'NR == 1 { print $1 }' "$CADDY_SITE")"
    echo "Keeping hostname $DOMAIN from $CADDY_SITE"
  fi
  [[ -n "$DOMAIN" ]] || { usage >&2; die "give the hostname, e.g. ./deploy/setup.sh basal.example.com"; }
  valid_hostname "$DOMAIN" || die "'$DOMAIN' is not a hostname (no https://, no path)."
  [[ "$DOMAIN" != *example.com ]] || die "replace the example hostname with your own."

  step "System packages"
  sudo apt-get update
  sudo apt-get install -y git build-essential sqlite3 curl openssl ca-certificates gnupg
  # Caddy is in Debian 12 and recent Ubuntu; older releases get Caddy's official repository.
  if ! apt-cache policy caddy 2> /dev/null | grep -q 'Candidate: [0-9]'; then
    curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt |
      sudo tee /etc/apt/sources.list.d/caddy-stable.list > /dev/null
    sudo chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
    sudo apt-get update
  fi
  sudo apt-get install -y caddy

  step "Rust via mise (version from .tool-versions)"
  [[ -x "$HOME/.local/bin/mise" ]] || curl -fsSL https://mise.run | sh
  # shellcheck disable=SC2016 # written literally; expands when ~/.bashrc runs
  grep -qs 'mise activate' "$HOME/.bashrc" ||
    echo 'eval "$(~/.local/bin/mise activate bash)"' >> "$HOME/.bashrc"
  export PATH="$HOME/.local/bin:$PATH"
  (cd "$REPO" && mise install --yes)

  step "Config file $ENV_FILE (existing values are kept)"
  if [[ ! -f "$ENV_FILE" ]]; then
    cp "$REPO/deploy/env.example" "$ENV_FILE"
  fi
  chmod 600 "$ENV_FILE"
  configure_google
  echo "Google Health: $GOOGLE_STATE"
  addr="$(env_get ADDR)"
  addr="${addr:-127.0.0.1:3310}"
  db_path="$(env_get DATABASE_PATH)"
  db_path="${db_path:-/var/lib/basal/basal.db}"

  step "Caddy for $DOMAIN"
  sudo mkdir -p /etc/caddy/sites
  # One file per project, imported by the main Caddyfile. Keep anything already there.
  grep -qs 'import /etc/caddy/sites/\*.caddyfile' /etc/caddy/Caddyfile ||
    echo 'import /etc/caddy/sites/*.caddyfile' | sudo tee -a /etc/caddy/Caddyfile > /dev/null
  # Older setups symlinked this file into the repo; writing through the link would edit the repo.
  sudo rm -f "$CADDY_SITE"
  render_caddyfile "$DOMAIN" | sudo tee "$CADDY_SITE" > /dev/null
  sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile > /dev/null
  sudo systemctl enable --now caddy
  sudo systemctl reload caddy

  step "systemd units and backup directory"
  sudo install -d -o "$RUN_USER" -m 700 "$BACKUP_DIR"
  local u
  for u in basal.service basal-backup.service; do
    render_unit "$u" | sudo tee "/etc/systemd/system/$u" > /dev/null
  done
  sudo cp "$REPO/deploy/basal-backup.timer" /etc/systemd/system/
  sudo systemctl daemon-reload

  step "Build and start the server"
  (cd "$REPO/backend" && mise exec -- cargo build --release --locked)
  sudo systemctl enable basal
  sudo systemctl restart basal
  sudo systemctl enable --now basal-backup.timer

  step "Checks"
  for i in $(seq 1 20); do
    curl -fsS "http://$addr/api/healthz" > /dev/null 2>&1 && break
    ((i < 20)) || { sudo journalctl -u basal -n 30 --no-pager >&2; die "the server did not answer on $addr."; }
    sleep 1
  done
  echo "Server answers on $addr"
  sudo systemctl start basal-backup.service
  echo "Latest backup: $(find "$BACKUP_DIR" -name 'basal-*.db' -printf '%f\n' | sort | tail -1)"

  if [[ -n "$email" ]]; then
    step "Account for $email"
    # A clean environment: the account commands read only DATABASE_PATH, and the GOOGLE_* variables
    # this script was started with would otherwise look like a partial Google config and stop them.
    if ! (cd "$REPO/backend" && env -i PATH="$PATH" HOME="$HOME" TERM="${TERM:-dumb}" \
      DATABASE_PATH="$db_path" ./target/release/basal create-user "$email"); then
      email_failed=1
      echo "Could not create $email. The error above says why (an existing account is reported as such)." >&2
    fi
  fi

  cat << EOF

Done. Basal is running behind Caddy at https://$DOMAIN
  Google Health: $GOOGLE_STATE

Left for you:
  - Check from your laptop: curl https://$DOMAIN/api/healthz
EOF
  [[ -n "$email" && -z "$email_failed" ]] || cat << EOF
  - Create your account:
      cd $REPO/backend && env -i PATH="\$PATH" HOME="\$HOME" DATABASE_PATH=$db_path ./target/release/basal create-user ${email:-you@example.com}
EOF
  cat << EOF
  - In Google Cloud, add every person who will connect a Fitbit as a test user.
  - In the app, tap "Change" under the server and enter https://$DOMAIN

Deploy later changes:  $REPO/deploy/deploy.sh
Logs:                  journalctl -u basal -f
Config:                $ENV_FILE (then: sudo systemctl restart basal)
EOF
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
