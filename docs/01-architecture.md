# 01 — Architecture

Two services, two different trust stories. The tunnel carries session traffic but is
cryptographically blind to it. The push relay carries notification metadata and an
opaque ciphertext.

## Topology

```
                       ┌──────────────────────── node-a (10.0.0.10) ──────────────┐
                       │                                                               │
 phone (Android)       │  ns: opentunnel              ns: notify                      │
   │                   │  ┌───────────────────┐     ┌───────────────────┐             │
   │ TLS, SNI=         │  │ relay pod         │     │ notify-relay pod  │             │
   │ <route>.<id>.relay├─┤  opentunnel-server│     │  /v2/register     │◄─ nginx :443│
   │                   │  │  :8443            │     │  /v2/notify/…     │  notify…  │
   │ 203.0.113.10:443 │  │  mysql sidecar    │     └────────┬──────────┘             │
   │      │            │  └────────┬──────────┘              │ FCM HTTP v1            │
   │      │ nginx stream          │ bridge WS                ▼                        │
   │      ▼ (ssl_preread)         │                    fcm.googleapis.com               │
   │  relay NodePort 30443        │                      → Google → phone              │
   │                   └───────────┼──────────────────────────────────────────────────┘
   │                               │
   │                     laptop: opencode serve
   │                     (terminates TLS, plaintext to 127.0.0.1:49374)
```

Hostnames:

| Name | Serves | Certificate |
| --- | --- | --- |
| `relay.example.com` | relay API: tunnel provisioning, certificate endpoint, bridge | public `*.example.com` |
| `<id>.relay.example.com` | one tunnel hostname | private CA (per client) |
| `<route>.<id>.relay.example.com` | the actual pairing/UI host | private CA (per client) |
| `notify.example.com` | push relay | public `*.example.com` |

## Session path

1. `opencode service set env OPENTUNNEL_API https://relay.example.com`, then
   `opencode service set remote true` and `opencode pair --remote`.
2. The client calls `POST /api/tunnel`, generates a P-256 key **on the laptop**, makes
   a CSR and asks the relay to sign it. The relay signs with its own CA; the key never
   leaves the laptop.
3. The client opens a bridge WebSocket to `/api/tunnel/:id/connect`, claims a random
   16-hex route and gets the public URL
   `https://<route>.<id>.relay.example.com/auth/connect/<code>`.
4. The phone resolves that name (wildcard DNS) to `203.0.113.10`, and nginx's stream
   router sees the ClientHello, matches the `*.relay` suffix and pipes the raw TLS
   stream to the relay with a PROXY header.
5. The relay reads only the SNI, picks the bridge and forwards ciphertext frames. The
   laptop terminates TLS with the CA-signed certificate for `<id>.relay…` and
   forwards plaintext to `127.0.0.1:49374`.

What the relay can see: tunnel id, token, CSR (public), route names, the phone's IP,
SNI, ALPN, frame sizes and timing. What it never has: the tunnel private key, the
pairing code (inside TLS), HTTP bodies, prompts, files, model output, the server
password.

Why the tunnel certificate is not the wildcard: the client has to terminate TLS for
its own hostname, so *its* key must be the one in the certificate. A shared wildcard
would mean shipping one private key to every client and letting the relay (or anyone
with the key) impersonate any tunnel. That is the whole point of the design.

## Notification path

1. The phone asks `POST https://notify.example.com/v2/register` with its FCM
   token, environment `fcm` and a random `ref`; it receives a sealed callback URL
   (30 days).
2. It hands that URL to its own OpenCode server. Only public keys cross that wire.
3. On a finished run the server POSTs `{box}` (or `{box, silent}`) to the callback.
   `box` is AES-256-GCM ciphertext under a P-256 ECDH key shared server↔phone; the
   relay cannot open it.
4. The relay unseals the token from the path and sends an FCM data message; Google
   wakes the phone; the app decrypts and shows the text.

What the relay sees: FCM token, `ref`, platform, timestamps, ciphertext. Google sees
the same minus `ref` semantics.

## Network and names

| Thing | Value |
| --- | --- |
| Relay public address | `203.0.113.10:443` (dedicated to raw TLS; nginx demuxes by SNI) |
| Tunnel DNS | `relay` + `*.relay` A → `203.0.113.10` |
| Push DNS | `notify` A → `203.0.113.11` (ordinary nginx vhost) |
| Relay service | NodePort `30443` → pod `:8443`, `externalTrafficPolicy: Local` |
| Push service | NodePort `30480` → pod `:8080` |
| Relay database | MySQL 8 sidecar, `127.0.0.1:3306`, PVC `opentunnel-mysql` |

## Why the relay cannot sit behind an http vhost

`opentunnel-server` must read the ClientHello itself: for `relay` it terminates TLS
with the public certificate, and for tunnel hosts it forwards the handshake to the
bridge. Anything that terminates TLS first (nginx `proxy_pass`, Cloudflare, Traefik,
an Ingress) destroys that, so the relay needs the socket. `nginx stream` with
`ssl_preread` gives it exactly that while keeping the address shared with the existing
sites.

`notify` deliberately lives *outside* the `relay` suffix, so the router's rule
stays "everything under relay is the relay, everything else is nginx" with no
exception list. It is also one label under `example.com`, so it is covered by
the certificate that already exists.
