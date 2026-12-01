# Couchjet install count

A Cloudflare Worker that counts installs and daily active devices per platform. It stores no
user ID, no device ID, no IP address and no cookie, and nothing about consoles or PSN.

## What the apps send

Once for the first launch (`install`), and at most once a UTC day (`active`):

```json
{"event":"active","platform":"macos","version":"0.1.0"}
```

- `event`: `install` or `active`
- `platform`: `macos`, `ipados`, `android` or `androidtv`
- `version`: the app's version string

The worker rejects anything else. It never reads request headers, `request.cf` or the client IP,
and it stores only those three strings (`blobs: [event, platform, version]`, `indexes: [platform]`).
The apps send nothing unless an endpoint URL is configured, and not when the "Count this install"
switch in Settings is off.

## Deploy

```sh
cd tools/count
npx wrangler deploy
```

Then put the worker's URL plus `/v1` (for example `https://couchjet-count.<you>.workers.dev/v1`)
into the app configs:

- Mac and iPad: `CouchjetCountURL` in `apps/apple/Info.plist` and `apps/apple/Info-iPad.plist`
- Android: the Gradle property `couchjet.countUrl` (`-Pcouchjet.countUrl=...` or in `~/.gradle/gradle.properties`)

An empty URL (the default) means the app makes no request at all.

## Test

```sh
node --test tools/count/*.test.mjs
```

## Query

Use the Analytics Engine SQL API. The API token needs the permission Account | Account Analytics | Read.

```sh
curl "https://api.cloudflare.com/client/v4/accounts/{account_id}/analytics_engine/sql" \
  --header "Authorization: Bearer <API_TOKEN>" \
  --data "<SQL>"
```

Analytics Engine samples under load, so count with `SUM(_sample_interval)`, never `COUNT()`.

Installs per platform:

```sql
SELECT blob2 AS platform, SUM(_sample_interval) AS installs
FROM couchjet_counts
WHERE blob1 = 'install'
GROUP BY blob2
ORDER BY installs DESC
```

Daily active per platform, last 30 days:

```sql
SELECT toStartOfDay(timestamp) AS day, blob2 AS platform, SUM(_sample_interval) AS active
FROM couchjet_counts
WHERE blob1 = 'active' AND timestamp > NOW() - INTERVAL '30' DAY
GROUP BY day, blob2
ORDER BY day, platform
```

Data is kept for 3 months. The free tier allows 100,000 data point writes per day.
