# VPS setup (run once)

Debian 12+ or Ubuntu 22.04+ with systemd. You run as your normal non-root
user; the few root steps say `sudo`.

## Quick path: `deploy/setup.sh`

The script does sections 1 to 4 below in one go, plus the checks. It is safe to run again: it keeps your config and only fills in what is missing.

```bash
sudo apt install -y git
git clone <your repo url> ~/projects/basal && cd ~/projects/basal

# Point the DNS A record of your hostname at this box first.
GOOGLE_CLIENT_ID=123-abc.apps.googleusercontent.com GOOGLE_CLIENT_SECRET=... \
  ./deploy/setup.sh basal.example.com --email you@example.com
```

- **Google client:** pass it through the environment, not as arguments, so the secret stays out of shell history. On a terminal the script asks for it if it is missing; leave it blank to set up without Google and re-run later. It writes all four Google variables or none (section 4a), generates `TOKEN_ENCRYPTION_KEY` once and never replaces it.
- **`--email`:** creates your account after the first start (section 5) and asks for the password.
- **Re-runs:** you may leave out the hostname to keep the last one.

It prints what is left at the end: adding test users in Google Cloud and pointing the app at your server. The manual steps follow, for when you want to see or change each one. If the box already runs another project of this kind, steps 1–2 are done; skip to 3.

## 1. System packages

- `caddy` — the web server that gives the app HTTPS (encrypts traffic,
  fetches the certificate by itself)
- `git` — get the code
- `build-essential` — C linker for the Rust build
- `sqlite3` — used by the backup script

```bash
sudo apt update
sudo apt install -y caddy git build-essential sqlite3
```

## 2. Rust via mise

The server is a Rust binary built on the VPS. mise installs the exact
version pinned in `.tool-versions`, the same one you use locally.

```bash
curl https://mise.run | sh
echo 'eval "$(~/.local/bin/mise activate bash)"' >> ~/.bashrc
exec $SHELL

mise use -g rust@1.98.1
```

`deploy.sh` needs it on `PATH`, so run it from a shell where mise is
active. The service runs the compiled binary directly — no Rust at
runtime.

## 3. Domain

`basal.example.com` is a placeholder for your hostname. Add a DNS `A`
record for it pointing at the VPS's public IP so Caddy can fetch its
certificate. The repo's `deploy/basal.caddyfile` stays as it is: the
next step writes a copy with your hostname into `/etc/caddy/sites`.

## 4. Code, config, service, first deploy

```bash
git clone <your repo url> ~/projects/basal
chmod +x ~/projects/basal/deploy/*.sh

# Runtime config + secrets: ~/.basal.env, outside the repo, readable only by
# you (mode 600). systemd reads it when it starts the service, so the
# service can run with $HOME hidden. Edit it with `nano ~/.basal.env`
# and fill in the Google variables (section 4a).
cp ~/projects/basal/deploy/env.example ~/.basal.env
chmod 600 ~/.basal.env

# One Caddyfile per project, imported by the main one.
# Skip the first two lines if another project already set this up.
sudo mkdir -p /etc/caddy/sites
echo 'import /etc/caddy/sites/*.caddyfile' | sudo tee /etc/caddy/Caddyfile
# A copy of the repo's Caddyfile with your hostname on its first line.
sudo sed "1s/^[^ ]* {/basal.example.com {/" ~/projects/basal/deploy/basal.caddyfile \
  | sudo tee /etc/caddy/sites/basal.caddyfile > /dev/null

# Backups go here, owned by you (the backup service runs as your user).
sudo install -d -o "$USER" -m 700 /var/backups/basal

# Unit files have placeholders for your user and the repo path.
for u in basal.service basal-backup.service; do
  sed "s|REPLACE_WITH_YOUR_USER|$USER|g; s|REPO_PATH|$HOME/projects/basal|g; s|HOME_DIR|$HOME|g" \
    ~/projects/basal/deploy/$u | sudo tee /etc/systemd/system/$u > /dev/null
done
sudo cp ~/projects/basal/deploy/basal-backup.timer /etc/systemd/system/

sudo systemctl daemon-reload
sudo systemctl enable --now caddy
sudo systemctl reload caddy

# First build and start (runs as you; only the restart uses sudo).
~/projects/basal/deploy/deploy.sh
sudo systemctl enable basal
sudo systemctl enable --now basal-backup.timer
```

### 4a. Google Health

Follow `docs/google-health-setup.md` to create the Google Cloud OAuth
client, then set all four of these in `~/.basal.env` (all or none; with
some but not all set, the service refuses to start):

- `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`: from the OAuth client.
- `PUBLIC_URL`: `https://basal.example.com` (your hostname, no trailing
  slash). The redirect URI registered at Google must be
  `https://basal.example.com/api/google/callback`.
- `TOKEN_ENCRYPTION_KEY`: `openssl rand -base64 32`. It encrypts the
  stored Google tokens. Keep a copy somewhere safe but apart from the
  database backups: a backup holding both gives away every Google refresh
  token. Without the key, every user must reconnect; changing it has the
  same effect.

`SYNC_INTERVAL_SECS` (default 1800, minimum 300) sets how often the
server polls Google. Restart after editing: `sudo systemctl restart basal`.
Without the Google variables the server still runs; the app shows
"not configured" and nothing syncs.

Verify:

```bash
curl https://basal.example.com/api/healthz     # {"status":"ok"}
sudo systemctl start basal-backup.service      # one backup now
ls -l /var/backups/basal
systemctl list-timers basal-backup.timer
```

Notes:

- The server listens on `127.0.0.1:3310` (`ADDR` in the env file). Only
  Caddy is exposed publicly. Keep it that way: login rate limiting trusts
  the client address Caddy puts in `X-Forwarded-For`, which anyone who
  could reach the port directly could fake.
- The app signs in with a bearer token (`POST /api/auth/token`), so it
  works over HTTPS only, which Caddy provides. The browser cookie login is
  `Secure` for the same reason. Leave `COOKIE_SECURE` unset (= true) in the env file;
  `false` is for plain-http local dev (`make dev-be` sets it).
- The database is `/var/lib/basal/basal.db`. The unit's
  `StateDirectory=basal` creates `/var/lib/basal` owned by your user
  (mode 750) and keeps it writable despite `ProtectSystem=strict`.
- `/etc/caddy/sites/basal.caddyfile` is a rendered copy of the repo's
  Caddyfile, so the repo stays unmodified and `git pull` keeps working.
  After the repo's Caddyfile changes, re-run `deploy/setup.sh` (or the
  `sed` above) and reload Caddy: `sudo systemctl reload caddy`.
- Unit files and the env file are generated (sed), not linked, because
  systemd and the env file cannot contain placeholders. If you move the
  repo, regenerate them (and `daemon-reload`).
- To deploy without typing a password, add this with `sudo visudo`:
  `<youruser> ALL=(ALL) NOPASSWD: /bin/systemctl restart basal`

## 5. First user

There is no signup page. After the first deploy has built the binary,
create your account on the VPS:

```bash
cd ~/projects/basal/backend
DATABASE_PATH=/var/lib/basal/basal.db ./target/release/basal create-user you@example.com
```

It asks for the password twice, without echo (12 to 128 characters). It
refuses an email that already exists.

Run it as your normal user, not with `sudo`, and set only `DATABASE_PATH`:

- `~/.basal.env` holds the same `DATABASE_PATH` as the service uses. The
  command needs nothing else from it. Use the same `DATABASE_PATH` as in
  that file; the one above is the `env.example` default.
- `/var/lib/basal` belongs to your user, and so does the service. A
  command run as root can leave root-owned `-wal`/`-shm` files next to
  the database (for example while the service is stopped), and the service
  can then no longer write to it.
- The service can stay up. SQLite lets both processes use the database.

Reset a forgotten or leaked password the same way:

```bash
cd ~/projects/basal/backend
DATABASE_PATH=/var/lib/basal/basal.db ./target/release/basal set-password you@example.com
```

This also deletes every session of that user, so every device is signed
out and must sign in with the new password. Both commands take
`--password-stdin` to read the password from one line of stdin instead of
prompting, for scripts. The password is never a command-line argument, so
it stays out of `ps` and shell history.

## Deploys after that

```bash
~/projects/basal/deploy/deploy.sh
```

Pulls the latest code, builds the server, and restarts the service.

Logs: `journalctl -u basal -f` (backups: `journalctl -u basal-backup`)

## Backups and restore

`basal-backup.timer` runs `deploy/backup.sh` daily. It takes an online
copy with `sqlite3 .backup` into `/var/backups/basal/basal-<UTC stamp>.db`,
requires `PRAGMA integrity_check` to print `ok` (otherwise it deletes the
copy and fails the unit), then keeps the newest 14. These are on the same
disk — copy them off the box (e.g. `rsync`) if the data matters.

Restore:

```bash
ls /var/backups/basal
sudo systemctl stop basal
sudo -u "$USER" cp /var/backups/basal/basal-<stamp>.db /var/lib/basal/basal.db
# Stale WAL/shm files belong to the old database; they would corrupt the restore.
sudo rm -f /var/lib/basal/basal.db-wal /var/lib/basal/basal.db-shm
sudo systemctl start basal
```
