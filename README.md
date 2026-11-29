# opencodeselfrelay

Self-hosted replacement for the two Anomaly-operated services that the OpenCode V2
mobile app depends on:

| Anomaly service | Replaced by | Status |
| --- | --- | --- |
| `*.opentunnel.xyz` relay (`opencode pair --remote`) | `opentunnel-server` in namespace `opentunnel`, public TLS on `203.0.113.10:443` | **deployed** (image `f03dca0`), running on the local test issuer; needs ZeroSSL EAB + DNS-01 credentials and the IP cutover before it is public |
| `opencode-notify-relay.anomalyco.workers.dev` (push) | `notify-relay` in namespace `notify`, behind `notify.example.org` | **deployed** and reachable through nginx; needs a real FCM service account (currently a dummy key) |
| `opencode-voice-logs.anomalyco.workers.dev` (Developer Mode uploads) | not replaced — Developer Mode stays off | n/a |
| opencode.ai model catalog / update check | unchanged (public data, no session content) | n/a |

The Android app is forked so its relay URL and Firebase project are build inputs
instead of compiled constants (`android/`). The iOS app is closed source and stays
on Anomaly's relay.

## What stays the same (and why that is safe)

The tunnel is a blind TLS relay. The OpenCode server's P-256 key never leaves the
machine, TLS terminates inside the `opencode` process, and the relay only routes by
SNI and copies ciphertext. Moving the relay from Anomaly to this cluster changes
*who* sees metadata (visitor IPs, timing, byte counts, route names), not *whether*
content is readable — it was never readable by the relay.

Push is different: the payload is already end-to-end encrypted to the phone
(AES-256-GCM, key from P-256 ECDH), so the relay only ever holds the FCM token, the
`ref`, and an opaque box. Replacing it removes the third party, it does not change
the guarantee.

## Layout

```
docs/           architecture, relay, notifications, android fork, operations
k8s/relay/      opentunnel-server + MySQL sidecar
k8s/notify/     push relay
notify-relay/   the push relay itself (Bun/TypeScript)
nginx/          host nginx vhost for the push relay (+ notes on the raw-TLS path)
scripts/        build/push, deploy, the .178:443 cutover, android sync
android/        fork notes and the upstream-rebasing patch
```

## Read in this order

1. `docs/01-architecture.md` — what talks to what, and what each hop can see.
2. `docs/02-relay.md` — free the public IP, DNS-01, MySQL, deploy, cut over.
3. `docs/03-notifications.md` — wire contract and the FCM sender.
4. `docs/04-android-fork.md` — fork, retarget, and upstream sync.
5. `docs/05-operations.md` — deploy, verify, rotate, roll back, troubleshoot.
6. `docs/06-decisions.md` — why this shape and what was rejected.

## Conventions

Same as the other `~/dev/*k8s` projects: one namespace per service, numbered
manifests applied with `sudo kubectl apply -f`, images built with `nerdctl` and
pushed to `registry.example.org`, public ingress through the host nginx in
`/etc/nginx/sites-enabled` — except the tunnel, which needs raw TLS on its own
public IP and therefore bypasses nginx entirely.
