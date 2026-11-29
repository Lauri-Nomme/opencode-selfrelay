# 03 — The notification path

Replaces `https://opencode-notify-relay.anomalyco.workers.dev`. Served at
`https://notify.example.com`: an ordinary nginx vhost on
`203.0.113.11:443`, covered by the existing `*.example.com` certificate, so
no new certificate and no ACME order are involved.

## Who talks to whom

```
phone ──POST /v2/register──► notify.example.com   (this repo)
   ▲                              │ seal {token, env, ref}
   │ {callbackURL, expiresAt}     ▼
   │                       https://notify.example.com/v2/notify/<sealed>
   │
   └── hands callbackURL to its own OpenCode server
                       └── on run end: POST {box} | {box, silent}
```

`box` comes from the **OpenCode server** (AES-256-GCM under a P-256 ECDH key shared
with the phone); the relay is a courier.

## Wire contract (from app and server source)

### `POST /v2/register`

```json
{"token": "<FCM registration token>", "environment": "fcm", "ref": "<uuid4 lowercase>"}
```

`200`:

```json
{"callbackURL": "https://notify.example.com/v2/notify/<sealed>",
 "expiresAt": "2026-12-29T12:00:00.000Z"}
```

The app requires: https, same host **and port** as its compiled `RELAY_URL`, no
userinfo/query/fragment, path exactly `/v2/notify/<sealed>` with `sealed` in
`[A-Za-z0-9_-]{1,1024}`, a future `expiresAt`, no redirects followed, 3 s timeout,
fails open (sends without notifications on any error).

### `POST /v2/notify/:sealed`

`{box}` or `{box, silent}`. `404`/`410` makes the OpenCode server forget the device;
any 2xx counts as delivered.

The relay sends an FCM HTTP v1 data message:

```json
{"message":{"token":"…","data":{"opencode":"{\"v\":2,\"ref\":\"…\",\"box\":\"…\"}"},
 "android":{"priority":"HIGH","ttl":"3600s","collapse_key":"<ref>"}}}
```

`NotificationContent` requires `v` to be the number 2 and reads only `ref` and `box`.
`silent` has no FCM equivalent (data messages never raise a system notification) and
is ignored.

### Sealed callback

`sealed` = base64url(`nonce|AES-256-GCM(SEAL_SECRET, AAD="opencode-notify-v2")`),
plaintext `{"t":token,"e":"fcm","r":ref,"x":expiry_ms}`.

The path is a bearer capability: keep `SEAL_SECRET` secret, never log the path, and
keep the 30-day expiry. Rotating the secret invalidates outstanding callbacks; phones
re-mint on their next send.

## FCM credentials

1. Firebase project → add an Android app with package `ai.opencode.mobilecode` (the
   fork keeps upstream's `applicationId`; change both if you want the fork to install
   beside the official app).
2. Project settings → Service accounts → new private key (JSON).
3. `k8s/notify` Secret: `FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`, `FCM_PRIVATE_KEY`, plus
   `SEAL_SECRET` and `BASE_URL=https://notify.example.com`.
4. The fork ships the matching `google_app_id` / `gcm_defaultSenderId` /
   `google_api_key` / `project_id` resources; a token from another project yields
   `SENDER_ID_MISMATCH`, which the relay answers as `410` and the server drops.

## What the relay sees

| Sees | Does not see |
| --- | --- |
| FCM token, `ref`, platform, timestamps, ciphertext length | keys, titles, bodies, session ids, file names |
| phone IP (nginx, if it logged; the vhost has `access_log off`) | which project or repo a session touched |

Google additionally sees the token, the device and the ciphertext.

## Hostname choice

`notify.example.com` (this design) versus the alternatives:

| Option | Certificate | SNI router | Verdict |
| --- | --- | --- | --- |
| `notify.example.com` | covered by the existing `*.example.com` (one label) | outside the `relay` suffix, so the default branch handles it with no exception | **chosen** |
| `notify.relay.example.com` | two labels → needs a new `*.relay` certificate or a single-name order | one label under `relay`, i.e. inside the relay's SNI rule, so the router would need an explicit exclusion | rejected: a certificate and a special case, for a name |
| `notify.example.org` | already existed | outside the suffix | rejected: keeps a second public domain for one service |

The simplification is real: one name outside the tunnel namespace removes both the
certificate and the router exception.

## Implementation notes

`notify-relay/src/index.ts`, no dependencies (Bun + `node:crypto` + `fetch`):

- `POST /v2/register` validates token/ref/environment, seals, returns the URL;
- `POST /v2/notify/:sealed` unseals, rejects expired, sends FCM, maps `UNREGISTERED`
  and `INVALID_ARGUMENT` to `410`, auth/quota problems to `502` (never makes the server
  drop a device for our own misconfiguration);
- `GET /health`;
- token buckets per IP, one replica so they are exact;
- OAuth2 token for FCM cached in memory.

No database: the sealed URL is the registration, so there is nothing to leak, back up
or enumerate.

## The server-side plugin must allow our relay origin

The push path on the OpenCode server is a plugin (`opencode-mobile-notifications`,
plugin id `opencode-notify-callback`). It validates the phone's callback URL against
a relay allowlist that defaults to Anomaly's worker only, so a self-hosted
registration is rejected with HTTP 400 (`POST /api/rpc/mobile-notifications/pair`).

Install it and widen the allowlist in `~/.config/opencode/opencode.json`:

```json
"plugins": [
  "/path/to/existing/plugin",
  { "package": "opencode-mobile-notifications",
    "options": { "relayOrigins": ["https://notify.example.com"] } }
]
```

(`opencode plugin add opencode-mobile-notifications` adds the plain string; replace it
with the object above.) The plugin also supports `allowHTTP`, `timeoutMs`,
`titleLimit` and `generate` options. The server reloads config on its own; verify with
`curl -u opencode:<pw> http://127.0.0.1:49374/api/plugin` — the id must be `active`.
