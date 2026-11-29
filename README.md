# opencodeselfrelay

Self-hosted replacement for the two Anomaly-operated services the OpenCode V2 mobile
app depends on. Everything runs on this host and in this cluster; no third party
sees tunnel traffic, and no new certificates or ACME orders are involved.

| Anomaly service | Replaced by | Where |
| --- | --- | --- |
| `*.opentunnel.xyz` relay (`opencode pair --remote`) | `opentunnel-server` + MySQL, NodePort 30443 | `relay.example.com`, raw TLS on `203.0.113.10:443` |
| `opencode-notify-relay.anomalyco.workers.dev` | `notify-relay` (Bun, stateless), NodePort 30480 | `notify.example.com` (nginx vhost) |
| `opencode-voice-logs.anomalyco.workers.dev` | not replaced — Developer Mode stays off | n/a |
| model catalog / update check | unchanged (public data) | n/a |

## The shape of it

```
                        203.0.113.10:443
                                │
                    nginx stream, ssl_preread
                    │                        │
   *.relay / relay            everything else (incl. notify)
                    │                        │
        relay pod :8443                 nginx http :8443 (loopback)
        + MySQL sidecar                 existing sites, unchanged
                    │
        bridge WebSocket → laptop (opencode serve, terminates TLS)
```

- **No ACME, no new certificate.** `relay` and `notify` are each one label under
  `example.com`, so the existing `*.example.com` lineage covers both.
  Per-tunnel certificates cannot come from a wildcard (the private key would have to
  be on every client), so the relay signs them with its own CA and the forked app
  trusts that CA.
- **No DNS wildcard certificate order.** The zone itself now supports wildcard
  *records* (`*.relay` → the relay IP); that is a patch to the local `dnsserver`,
  with unit and integration tests and a hardened release build.
- **Sites keep their public IP, DNS and certificates.** The only change on the host
  is that four vhosts listen on `127.0.0.1:8443` behind the SNI router, receiving the
  real client address through PROXY protocol.

## Layout

```
docs/           architecture, relay, notifications, android, operations, decisions
k8s/relay/      opentunnel-server + MySQL sidecar, NodePort 30443
k8s/notify/     push relay, NodePort 30480
nginx/          the stream router, the realip snippet, the notify vhost
notify-relay/   the push relay itself (Bun, no dependencies, no database)
scripts/        build/push, deploy, smoke test, android retarget/sync
android/        fork notes, retarget env template, upstream-rebasing patches
```

## Read in this order

1. `docs/01-architecture.md` — what talks to what and what each hop can see.
2. `docs/02-relay.md` — the tunnel: certs, CA, DNS, SNI router, deployment.
3. `docs/03-notifications.md` — push wire contract and the FCM sender.
4. `docs/04-android-fork.md` — the two patches, retargeting, upstream sync.
5. `docs/05-operations.md` — deploy, verify, rotate, back up, roll back.
6. `docs/06-decisions.md` — every choice with its alternatives and trade-offs.
7. `docs/07-dnsserver.md` — the wildcard-record patch, its tests and its build.

## Status

| Piece | State |
| --- | --- |
| relay | deployed (`relay:f03dca0`), apex on the public wildcard cert, end-to-end tunnel verified |
| private CA | generated and stored in MySQL (`meta.test_ca`); one tunnel verified against it |
| notify | deployed, `https://notify.example.com/health` and `/v2/register` verified |
| dnsserver | patched, tested, hardened build deployed; `relay`, `*.relay`, `notify` resolve |
| nginx | SNI router live, all previously served sites verified unchanged |
| Android fork | 2 commits pushed on `selfrelay`; **not compiled yet** (no Android SDK on this host) |
| push to a real phone | pending Firebase project + app build |
