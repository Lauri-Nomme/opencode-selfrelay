# 03 — The notification path

Replaces `https://opencode-notify-relay.anomalyco.workers.dev` (a Cloudflare Worker
Anomaly runs). The contract below is what the OpenCode Android app and the OpenCode
server already speak; nothing on the server side changes, and the app needs one
constant retargeted (plus a Firebase project).

## Who talks to whom

```
phone app ──POST /v2/register──►  notify.example.org   (this repo)
   ▲                                  │ seal {token, env, ref}
   │ {callbackURL, expiresAt}         ▼
   │                          https://notify.example.org/v2/notify/<sealed>
   │
   └── hands callbackURL to its own OpenCode server (pairNotificationPreview)
                       │
                       └── on run end: POST {box} | {box, silent}
```

`box` is produced by the **OpenCode server**, not by the phone: AES-256-GCM under a
key derived from P-256 ECDH between the server keypair and the phone keypair (HKDF,
salt = `ref`, info = `OpenCode mobile notifications v2`,
`packages/core/src/push/crypto.ts`). The relay is a courier for that ciphertext.

## Wire contract (verified against app + server source)

### `POST /v2/register`

```json
{"token": "<FCM registration token>", "environment": "fcm", "ref": "<uuid4 lowercase>"}
```

Answers `200`:

```json
{"callbackURL": "https://notify.example.org/v2/notify/<sealed>", "expiresAt": "2026-12-29T12:00:00.000Z"}
```

The app's validators (`SessionNotifications.isEncryptedCallback`) require:

- `https`, same host **and port** as its compiled `RELAY_URL`
- no userinfo, query or fragment
- path exactly `/v2/notify/<sealed>`, `sealed` in `[A-Za-z0-9_-]{1,1024}`
- `expiresAt` in the future (ISO 8601, milliseconds accepted)
- redirects are **not** followed; the call times out after 3 s and fails open

Anything else and the phone simply sends without notifications — never an error to
the user.

### `POST /v2/notify/:sealed`

```json
{"box": "<base64 nonce|ct|tag>"}
{"box": "<base64>", "silent": true}
```

- `404` or `410` makes the OpenCode server forget the device
  (`push/sender.ts` → `list.removeGone`).
- Any `2xx` counts as delivered. `429`/`5xx` are retried by the server's HTTP client
  handling; keep the body small and the handler fast.
- The box is at most 2700 bytes of plaintext; base64 inflates it, so allow ~4 KiB.

The relay turns this into an FCM HTTP v1 data message:

```json
{"message": {
  "token": "<from sealed>",
  "data": {"opencode": "{\"v\":2,\"ref\":\"…\",\"box\":\"…\"}"},
  "android": {"priority": "HIGH", "ttl": "3600s", "collapse_key": "<ref>"}
}}
```

`NotificationContent` requires `v` to be the **number** 2 and reads only `ref` and
`box`; everything else is ignored, so a presentation field can never influence what
is shown. `silent` has no FCM equivalent (data-only messages never raise a system
notification); the relay accepts and ignores it. `collapse_key` per `ref` replaces
older notifications of the same server instead of stacking them.

### Crypto of the sealed callback

`sealed` = base64url(`nonce(12) | AES-256-GCM(secret, AAD="opencode-notify-v2")`),
plaintext `{"t": <fcm token>, "e": "fcm", "r": <ref>, "x": <expiry ms>}`.

- `SEAL_SECRET` is 32 random bytes, base64, in a k8s Secret.
- The path is a bearer capability: whoever has it can push to that phone. That is
  why it expires (30 days), why the app re-mints before reuse, and why the relay
  must never log the path, the token or the box.
- Rotating `SEAL_SECRET` invalidates every outstanding callback; phones re-register
  on their next send (they retry a failed mint after 60 s).

## FCM credentials

The relay needs a Firebase service account with the *Firebase Cloud Messaging API*
enabled, and the **forked app must be built against the same Firebase project**
(otherwise the token belongs to another sender and FCM answers `SENDER_ID_MISMATCH`).

1. Firebase console → create project `selfrelay-demo` (or reuse one).
2. Add an Android app with package `ai.opencode.mobilecode` (the fork keeps it; if
   you change `applicationId`, use that instead).
3. Project settings → Service accounts → generate a private key (JSON).
4. Put `project_id`, `client_email`, `private_key` into the `notify` Secret.

The fork does not use the `google-services` Gradle plugin; it ships the four string
resources Firebase reads at init (`google_app_id`, `gcm_defaultSenderId`,
`google_api_key`, `project_id`), which keeps the patch to the app small and avoids
a `google-services.json` in the build.

## What the relay sees

| Sees | Does not see |
| --- | --- |
| FCM token, `ref`, platform, timestamps, box length | keys, titles, bodies, session ids, file names |
| phone IP (via nginx `X-Forwarded-For`, if logged) | which project/repo the session touched |

Google additionally sees the FCM token, the device, and the ciphertext.

## Implementation notes

`notify-relay/src/index.ts`, no dependencies (Bun + `node:crypto` + `fetch`):

- `POST /v2/register` — validates token/ref/environment, seals, returns the URL.
- `POST /v2/notify/:sealed` — unseals, rejects expired, sends FCM, maps FCM
  `UNREGISTERED`/`INVALID_ARGUMENT` to `410`.
- `GET /health` — liveness for the k8s probes.
- Token bucket per IP on both routes (in-memory; one replica, so it is exact).
- OAuth2 token for FCM cached in memory, refreshed 5 min before expiry.

Deploy with `k8s/notify/`, expose through the host nginx
(`nginx/notify.example.org`), then set the fork's `RELAY_URL` to
`https://notify.example.org` and rebuild.

## Verifying without a phone

```bash
# register (fake but well-formed FCM token)
curl -s https://notify.example.org/v2/register -H 'content-type: application/json' \
  -d '{"token":"'"$(openssl rand -hex 80)"'","environment":"fcm","ref":"'"$(uuidgen | tr A-Z a-z)"'"}'

# notify with a garbage box: expect 200 if the token is real, 410 if FCM rejects it
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://notify.example.org/v2/notify/<sealed>" \
  -H 'content-type: application/json' -d '{"box":"AAAA"}'

# health
curl -s https://notify.example.org/health
```

A full end-to-end test needs a real FCM token, i.e. the forked app installed on the
phone with notifications enabled.
