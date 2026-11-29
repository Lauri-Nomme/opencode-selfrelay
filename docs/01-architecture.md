# 01 — Architecture

Two services, two very different trust stories. The tunnel carries session traffic
but is cryptographically blind. The push relay carries notification metadata and an
opaque ciphertext.

## Target state

```
                       ┌──────────────────────── node-a (10.0.0.10) ─────────────┐
                       │                                                              │
 phone (Android)       │  ns: opentunnel            ns: notify                        │
   │                   │  ┌──────────────────┐     ┌──────────────────┐               │
   │ TLS, SNI=         │  │ relay pod        │     │ notify-relay pod │               │
   │ <route>.<id>.tun… ├──┤  opentunnel-     │     │  /v2/register    │◄── nginx :443 │
   │                   │  │  server  :8443   │     │  /v2/notify/…    │    (notify.…) │
   │ 203.0.113.10:443 │  │  mysql   :3306   │     └────────┬─────────┘               │
   │      │            │  └────────┬─────────┘              │ FCM HTTP v1             │
   │      │ DNAT                bridge WS                   ▼                         │
   │      ▼            │           │                   fcm.googleapis.com              │
   │  node:30443       │           │                     → Google → phone             │
   │                   └───────────┼─────────────────────────────────────────────────┘
   │                               │
   │                      laptop/desktop: opencode serve
   │                      (terminates TLS, plaintext to 127.0.0.1:49374)
   ▼
 the phone only ever sees the tunnel URL; no Google/Apple/Anomaly in the session path
```

## Session path (relay)

1. `opencode service set env OPENTUNNEL_API https://tunnel.example.com` + `remote true`.
   The background service's `OpenTunnelClient` reads `OPENTUNNEL_API` (SDK default
   when no `api` option is passed — `packages/cli/src/services/remote-tunnel.ts`
   calls `OpenTunnelClient.layer()` with no arguments).
2. First run: `POST /api/tunnel` → tunnel id + token; the client generates a P-256
   key and CSR locally, `POST /api/tunnel/:id/certificate`; our relay issues the
   certificate through ACME DNS-01 for `<id>.tunnel.example.com` + wildcard
   `*.<id>.tunnel.example.com`. The private key never leaves the laptop.
3. The client opens a bridge WebSocket to `/api/tunnel/:id/connect` and claims a
   random 16-hex route. `opencode pair --remote` prints
   `https://<route>.<id>.tunnel.example.com/auth/connect/<code>`.
4. The phone connects to `203.0.113.10:443`; the relay reads only the TLS
   ClientHello, picks the bridge, and pipes ciphertext frames. The laptop terminates
   TLS and forwards plaintext to `127.0.0.1:49374`.

What our relay sees: tunnel id/hostname, token, CSR (public), claimed routes, the
phone's IP:port, SNI, ALPN, frame sizes and timing, handshake bytes. What it never
has: the P-256 private key, the pairing code (it travels inside the TLS session),
HTTP headers/bodies, prompts, filenames, model output, the server password.

Differences from Anomaly's deployment:

| | Anomaly | ours |
| --- | --- | --- |
| TLS front | Cloudflare proxies `opentunnel.xyz` | nothing in front; the Rust binary owns `:443` |
| Machines | several Fly.io regions + mesh | one pod on `node-a` (no `INTERNAL_LISTEN`) |
| Database | PlanetScale MySQL | MySQL 8 sidecar, loopback, no TLS needed |
| Certificates | ZeroSSL DV90, EAB | ZeroSSL DV90, EAB (ACME here requires EAB), DNS-01 through our hook |
| Analytics | platform event stream | off (`ANALYTICS_URL` unset) |
| Logs | Fly logs | `kubectl logs`, JSON |

Single region means no mesh and no cross-region forwarding: if the pod is down, the
tunnel is down. That is the price of not having a third party.

## Notification path

Unchanged in shape, different operator:

1. Phone asks the relay `POST /v2/register {token, environment:"fcm", ref}`; the
   relay seals `{token, environment, ref}` into the callback path and answers
   `{callbackURL, expiresAt}` (30 days).
2. The phone hands that callback URL to its OpenCode server
   (`pairNotificationPreview` → `POST /api/notify/...` on the local server; only
   public keys cross that wire).
3. On a finished run the OpenCode server POSTs `{box}` or `{box, silent}` to the
   callback URL. `box` is AES-256-GCM ciphertext under a P-256 ECDH key shared
   between the server and the phone; the relay cannot open it and does not need to.
4. The relay resolves the sealed token and sends an FCM data message
   `{"opencode":"{\"v\":2,\"ref\":…,\"box\":…}"}`; Google wakes the phone, the app
   decrypts, shows "OpenCode / New activity" plus the decrypted text.

What our relay sees: FCM registration token, `ref` (random UUID per server/phone
pair), platform, push timestamps, ciphertext. What it never has: the ECDH secret,
titles, bodies, session ids, file names. Same for Google.

## Network and names

| Thing | Value |
| --- | --- |
| Relay public IP | `203.0.113.10` (`tun0`), dedicated to raw TLS after cutover |
| Relay domain | `tunnel.example.com` (apex cert issued by the relay itself) |
| Tunnel hosts | `<id>.tunnel.example.com`, `<route>.<id>.tunnel.example.com` |
| DNS | apex + `*` A → `203.0.113.10`; `_acme-challenge` TXT managed by the ACME hook |
| Relay service | NodePort `30443` → pod `:8443`, `externalTrafficPolicy: Local` |
| Host DNAT | `203.0.113.10:443` → `10.0.0.10:30443` (systemd unit, see docs/02) |
| Push relay | `notify.example.org` → nginx vhost → NodePort `30480` |
| MySQL | sidecar in the relay pod, `127.0.0.1:3306`, PVC `opentunnel-mysql` |

## Why the relay cannot sit behind nginx

`opentunnel-server` must read the ClientHello itself and either terminate TLS (apex)
or forward the raw handshake to a bridge (tunnel hosts). Anything that terminates
TLS in front — nginx `proxy_pass`, Cloudflare, Traefik — destroys that. It needs the
port, not a vhost. That is why the tunnel gets a dedicated public IP and the push
relay (ordinary HTTPS) gets the nginx vhost.
