# notify-relay

The push relay the forked Android app registers with. Deployed as
`registry.example.org/opentunnel/notify-relay`, namespace `notify`, behind the host
nginx at `notify.example.org`.

## Run locally

```bash
export BASE_URL=http://127.0.0.1:8080 SEAL_SECRET="$(openssl rand -base64 32)" \
       FCM_PROJECT_ID=demo FCM_CLIENT_EMAIL=demo@example.com \
       FCM_PRIVATE_KEY="$(openssl genrsa 2048)"
bun run src/index.ts
```

`BASE_URL` only has to be `https://…` in production; locally the register response
is still generated (the app rejects non-HTTPS callbacks, so local testing is about
the relay's behaviour, not the phone's).

## Contract

See `../docs/03-notifications.md`. Summary:

- `POST /v2/register` → `{callbackURL, expiresAt}` (30 days)
- `POST /v2/notify/<sealed>` → `200`, or `410` when FCM says the token is gone
- `GET /health`

## Env

| Name | Meaning |
| --- | --- |
| `BASE_URL` | public origin, must be `https://notify.example.org` in production |
| `SEAL_SECRET` | 32 random bytes, base64; rotating it invalidates all callbacks |
| `FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`, `FCM_PRIVATE_KEY` | Firebase service account |
| `TTL_DAYS` | callback lifetime, default 30 |
| `PORT` | default 8080 |

## Why there is no database

The sealed callback URL *is* the registration. Nothing to store, nothing to leak on
a restart, and no way for one tenant to enumerate another. Expiry is inside the
sealed payload; the only state is the in-memory FCM OAuth token and rate-limit
buckets, both disposable with one replica.
