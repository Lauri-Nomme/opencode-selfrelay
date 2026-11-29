# 06 — Decisions

Short ADRs: what was decided, what was rejected, and what it costs.

## D1 — Run the upstream OpenTunnel server instead of writing a tunnel

**Chosen:** `anomalyco/opentunnel` `crates/opentunnel-server`, unmodified, built
from a pinned upstream commit.

**Why:** the client side is fixed — `opencode pair --remote` embeds
`@opentunnel/client` and speaks a versioned protocol (bridge WebSocket, SNI
routing, CSR binding). Reimplementing the server means reimplementing TLS-handshake
replay, the bridge framing, ACME job leasing and the rate limits correctly, and
staying compatible when the client changes.

**Rejected:** a plain TCP/HTTP proxy (nginx, caddy-l4, frp) — none of them can
terminate TLS *at the laptop* while terminating the apex at the relay; a WireGuard
mesh (works, but requires the phone to join a VPN and gives no URL the app can
scan); Cloudflare Spectrum (paid, and Cloudflare sees the handshake).

**Cost:** we inherit the server's ACME machinery, which means DNS-01 credentials
for a zone. That is the only hard prerequisite of the whole project.

## D2 — Dedicate a public IP to raw TLS, DNAT to a NodePort

**Chosen:** `203.0.113.10:443` → `iptables DNAT` → `10.0.0.10:30443` →
relay pod `:8443`.

**Why:** the relay must read the ClientHello itself. Anything that terminates TLS
first (nginx `proxy_pass`, Cloudflare, Traefik, a k8s Ingress) destroys SNI
routing; a `LoadBalancer`/`hostPort` would bind `0.0.0.0:443` and collide with the
existing nginx vhosts bound to specific addresses. DNAT is one rule, survives
k3s restarts, and is trivially reversible.

**Rejected:** nginx `stream` SNI split — `libnginx-mod-stream` is not installed
(`--with-stream=dynamic`, module absent) and it would force every existing vhost on
that IP onto a loopback port with PROXY protocol. Documented as a fallback
(`docs/02-relay.md` §7), not used.

**Cost:** three domains (`loljews.com`, `dav.loljews.com`, `umsaywsjuo.dev`) move
from `203.0.113.10` to `203.0.113.11`; a two-stage cutover with dual-listen keeps
it zero-downtime.

## D3 — MySQL as a sidecar container

**Chosen:** `mysql:8.4` in the relay pod, `--bind-address=127.0.0.1`, PVC on
`local-path`; `DATABASE_URL` points at `127.0.0.1:3306`.

**Why:** the server requires verified TLS for non-loopback MySQL. A sidecar makes
the connection loopback, so there is no certificate to manage, no second Service,
and the database is unreachable from the rest of the cluster.

**Rejected:** separate MySQL Deployment + Service + TLS (more moving parts for one
consumer); PlanetScale/any hosted MySQL (that is the thing we are removing).

**Cost:** the two containers share a lifecycle; a MySQL restart briefly breaks the
relay's pool (sqlx reconnects, `STARTUP_DB_TIMEOUT_MS=180000` covers pod start).
Scaling the relay beyond one replica would force D3 to be revisited.

## D4 — Reimplement the push relay from the wire contract, stateless

**Chosen:** one Bun file, `POST /v2/register`, `POST /v2/notify/:sealed`,
`GET /health`, no database. The sealed callback URL *is* the registration.

**Why:** the upstream Worker is not open source; only its contract is observable
(app-side validators plus `packages/core/src/push/sender.ts`). That contract is
small and fully determined, and the payload is already end-to-end encrypted — the
relay has nothing to store except a token and a ref, so storing nothing is both
simpler and better.

**Rejected:** keeping the Worker (defeats the purpose); a stateful design with a DB
(adds an enumeration target and a backup problem for zero benefit); APNs support
(iOS app is closed source, see D6).

**Cost:** rotating `SEAL_SECRET` invalidates outstanding callbacks. Phones re-mint,
so this is a hiccup, not an outage.

## D5 — Fork the Android app with the smallest possible diff

**Chosen:** one commit adding `SelfRelayConfig` (defaults = upstream values) and an
empty Firebase resource file; two one-line wiring edits. Retargeting is done by
rewriting those two files from env, not by editing code.

**Why:** rebases stay trivial, defaults fail safe (unretargeted build behaves like
upstream), and a wiring regression is caught by assertions in
`scripts/android-sync.sh` before anything is pushed. The failure mode we designed
against is a clean rebase that silently drops the patch and re-points the app at
Anomaly.

**Rejected:** a Gradle plugin/`buildConfigField` codegen (more build surface, more
merge risk); a `google-services.json` + plugin (needs a generated file in the
working tree, plugin version churn); changing `applicationId` (would need a second
Firebase app registration and a separate Play listing; sideloading over the
official app is fine for personal use).

**Cost:** no automatic pairing deep link for our own domain unless `PAIR_HOST` is
retargeted and we serve a `/pair` page (not needed: the QR and the pairing code
both work).

## D6 — Android only; do not touch iOS

**Chosen:** the fork targets `anomalyco/opencode-android`. The iOS app keeps using
Anomaly's relay and push.

**Why:** the iOS app is closed source (`anomalyco/opencode-ios` does not exist), so
there is no constant to change and no way to audit what it actually sends — the App
Store privacy label claims five linked data categories while Google Play claims
none, and nothing public explains the gap.

**Cost:** an iPhone in the household would still transit Anomaly for both tunnel and
push, unless it pairs to the self-hosted tunnel manually (the tunnel URL is runtime
input, so *that* part works) and notifications are left off.

## D7 — Use the SDK's `OPENTUNNEL_API` env, keep `--url` as the fallback

**Chosen:** `opencode service set env OPENTUNNEL_API https://tunnel.example.com`, plus a
pinned opencode version.

**Why:** the client already honours the variable (`OpenTunnelClient.layer()` reads
`process.env`), and the managed service passes arbitrary env through, so this needs
no fork of the CLI and keeps the tunnel's auto-restart, stable hostname and cert
renewal. Upstream closed the feature request for a first-class relay flag
(#62073), so this is supported *behaviour* but not a documented *interface* — hence
the pin.

**Rejected:** forking the CLI (a second fork to maintain for one constant);
`--url` + an external tunnel manager such as `cloudflared` (an extra process that
terminates TLS in someone else's network).

**Cost:** a future opencode release could drop the env fallback. Detection is easy
(`opencode service logs` shows the tunnel hostname; if it says `opentunnel.xyz`, the
variable stopped being honoured) and the fallback is two commands.

## D8 — Leave the Developer Mode upload worker alone

**Chosen:** `opencode-voice-logs.anomalyco.workers.dev` stays in the fork, unused
while Developer Mode is off.

**Why:** its API is not public; reimplementing it would mean reverse-engineering a
debug feature that also uploads screenshots and call logs — the highest-sensitivity
path in the app for the least value.

**Cost:** an explicit operational rule: Developer Mode stays off on this build.
Documented in `android/README.md`.

## D9 — One replica, no mesh

**Chosen:** `INTERNAL_LISTEN=off`, one pod pinned to `node-a`.

**Why:** the mesh exists to spread bridges across Fly regions. With one site and one
phone/laptop pair there is nothing to spread, and a second replica would need shared
state plus internal tokens for no availability gain against a node-local PVC and a
single IP.

**Cost:** relay restarts drop live tunnels for a few seconds; the client reconnects
(the SDK backs off 250 ms → 30 s) and the phone's session survives because it is the
OpenCode server that holds state, not the relay.
