# Google Health setup (self-hosting)

Each Basal server needs its own Google Cloud OAuth client. This takes about 15 minutes. You need a Google account and your server's public HTTPS hostname (below: `basal.example.com`).

## 1. Project and API

1. Open the [Google Cloud console](https://console.cloud.google.com/) and create a project, for example "Basal".
2. Enable the **Google Health API** (`health.googleapis.com`): [API library page](https://console.developers.google.com/apis/library/health.googleapis.com) → **Enable**.

Google has no sandbox. Every project reads real data from the production API.

## 2. OAuth consent screen

1. Go to **Google Auth Platform → Branding**. Enter an app name (for example "Basal"), a support email and your developer contact email. A privacy policy and terms of service link are needed before you ask for verification.
2. Go to **Audience** ([direct link](https://console.developers.google.com/auth/audience)):
   - **User type:** External.
   - **Publishing status:** Testing.
   - **Test users:** add the Google account email of every person who will connect their Fitbit to your server, yourself included. Only these accounts can finish the consent screen while the app is in Testing.
3. Go to **Data Access** ([direct link](https://console.developers.google.com/auth/scopes)) → **Add or remove scopes**, search for "Google Health API" and select exactly these three, then **Save**:
   - `https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly` (steps, distance)
   - `https://www.googleapis.com/auth/googlehealth.health_metrics_and_measurements.readonly` (heart rate, resting heart rate, HRV, SpO2, breathing rate, skin temperature)
   - `https://www.googleapis.com/auth/googlehealth.sleep.readonly` (sleep)

## 3. OAuth client

1. Go to **Clients** → **Create client**.
2. **Application type:** Web application.
3. **Authorized redirect URIs:** add `https://basal.example.com/api/google/callback`. It must match `PUBLIC_URL` plus `/api/google/callback` exactly: same scheme, host and port, no trailing slash.
4. Create it, then copy the **Client ID** and **Client secret**.

## 4. Server config

Add these to `~/.basal.env` on the server (see `deploy/SETUP.md`), then `sudo systemctl restart basal`:

```bash
GOOGLE_CLIENT_ID=1234567890-abc.apps.googleusercontent.com
GOOGLE_CLIENT_SECRET=...
PUBLIC_URL=https://basal.example.com
TOKEN_ENCRYPTION_KEY=...   # output of: openssl rand -base64 32
```

- Set all four or none. With some but not all set, the server refuses to start. With none, the app shows "not configured" and nothing syncs.
- `TOKEN_ENCRYPTION_KEY` must be base64 of exactly 32 random bytes. Generate it with `openssl rand -base64 32`. It encrypts the Google tokens in the database. Keep a copy somewhere safe, separate from database backups: a backup holding both the database and the key gives away every user's Google refresh token. If the key is lost or changed, every user must reconnect.
- `PUBLIC_URL` must be `https://`. Plain `http://` is allowed only for `127.0.0.1` and `localhost` (local testing).

## 5. Before each user connects

Each user must first **sign in to the Google Health app** on their phone (the app that replaced the Fitbit app) with the same Google account they will connect. Otherwise Google reports that the account has no Google Health profile, and Basal shows "account not linked".

Then, in the Basal app, they tap **Connect your Fitbit**, approve all three permissions on Google's page, and return to the app, which finishes the link. The first sync imports the last 90 days. A consent link only works for the Basal account that opened it, so do not share it.

## Limits of an unverified app

Every Google Health scope is *Restricted*, so an unverified OAuth client has these limits:

- **7-day tokens in Testing.** While the publishing status is Testing, Google expires refresh tokens after 7 days. Each user must reconnect once a week. The app warns a day ahead.
- **100 users.** An unverified client is capped at 100 users, and in Testing only listed test users can connect.
- **Verification for a public or paid instance.** Serving more than 100 users, or anyone outside your own list, needs Google's OAuth verification plus a third-party security assessment for restricted scopes. After approval, set the publishing status to "In production". Plan for this taking weeks.

Switching an unverified app to "In production" may remove the 7-day expiry while keeping the 100-user cap, but users then see Google's "unverified app" warning. Google's Health docs do not confirm this, so test it before relying on it.

## Troubleshooting

| Basal shows | Cause | Fix |
|---|---|---|
| Not configured | One of the four variables is missing | Set all four and restart |
| Error "denied" after consent | The user declined, or their email is not a test user | Add them under **Audience → Test users** |
| Account not linked | No Google Health profile for that Google account | Sign in to the Google Health app first, then reconnect |
| Missing permissions | A checkbox was left unticked on Google's page | Reconnect and allow all three |
| Needs reconnect | Refresh token expired (7-day Testing limit) or was revoked | Reconnect |
| `redirect_uri_mismatch` on Google's page | The redirect URI differs from `PUBLIC_URL/api/google/callback` | Fix the URI in the OAuth client |
