# 06 — Decisions, with alternatives

Format: decision, why, what was rejected, what it costs.

## D1 — Share `203.0.113.10:443` with nginx via an SNI router

**Chosen:** `nginx stream` + `ssl_preread` owns the address; `relay`/`*.relay`
go raw to the relay NodePort, everything else goes to the existing http server moved
to `127.0.0.1:8443` with PROXY protocol.

**Why:** the relay must read the ClientHello (it terminates the apex itself and
forwards tunnel handshakes), so an http vhost cannot front it. Keeping the existing
sites on their public IP, DNS and certificates was a hard requirement.

| Alternative | Verdict |
| --- | --- |
| Move the .178 sites to `203.0.113.11` and give .178 to the relay | rejected by the owner: moving live sites is the thing to avoid |
| New public IP | provider-dependent, adds a DNS change, and the address was not available |
| Cloudflare Tunnel / frp / caddy | terminates TLS in someone else's network, so the relay stops being blind and the phone's certificate is no longer the relay's |
| Patch nginx | unnecessary: stock `ngx_stream_ssl_preread_module` is exactly this |

**Cost:** four vhosts now listen on loopback behind the router; a bug in the stream
config affects them all. Mitigated by keeping the address and certificates identical,
by `proxy_protocol` preserving `$remote_addr`, and by a rollback that is one file copy
plus a reload.

## D2 — No new certificate at all

**Chosen:** `relay.example.com` and `notify.example.com` both use
the existing public `example.com` lineage (`*.example.com` matches one
label each). Tunnel hostnames are signed by the relay's own CA.

**Why:** the owner's observation is correct and it collapses three problems into
none. A wildcard certificate cannot serve tunnel hostnames anyway — the client that
terminates TLS generates its own key, and shipping one wildcard key to every client
would let anyone impersonate any tunnel. So the only name that could benefit from a
new `*.relay` order is the apex, and the apex is already covered.

| Alternative | Verdict |
| --- | --- |
| New `*.relay.example.com` lineage (certbot + DNS-01) | covers the apex and `notify.relay`, but the apex is already covered and the tunnel names still need the CA; another renewal job for nothing |
| Expand the live `example.com` cert | rewrites a lineage ten vhosts depend on; one failed renewal breaks all of them |
| Wildcard cert *served to* clients | shares one private key with every client, destroys the trust model |

**Cost:** the apex Secret (`relay-apex-tls`) is a copy of the live lineage, so a
renewal needs a copy (one command, documented). The relay CA is one more anchor to
protect and back up.

## D3 — Private CA (`ISSUER=local`) for tunnel certificates

**Chosen:** the server's built-in CA, generated once, stored in MySQL.

**Why:** zero relay code changes, no ACME, no DNS hook, no tunnel hostnames in
Certificate Transparency. The only client that must change is the app we already fork
(one `domain-config` block and one raw resource).

| Alternative | Verdict |
| --- | --- |
| ZeroSSL/GTS ACME | stock server requires EAB (`acme.rs`); needs a DNS hook that creates TXT for arbitrary names, per-tunnel public orders, and leaks every tunnel name to a CA |
| Relay terminates tunnel TLS with the wildcard | loses end-to-end encryption and needs a protocol change in both relay and client |
| Give clients a pre-seeded wildcard identity | unsupported by the client, and shares one key across clients |

**Cost:** the CA's CN is upstream's `OpenTunnel insecure test CA` (renaming = patching
`issuer.rs`); losing the CA row invalidates every tunnel certificate and the app's
anchor; the app must bundle the CA (done in the fork) and any other browser must trust
it manually.

## D4 — MySQL sidecar, not the host PostgreSQL

**Chosen:** `mysql:8.4` in the relay pod, bound to `127.0.0.1`, PVC on `local-path`.

**Why:** the server is MySQL-only. Evidence: `sqlx` MySQL driver, MySQL DDL in
`migration.rs` (`AUTO_INCREMENT`, `utf8mb4`), MySQL upserts in `store.rs`, and upstream
runs it on PlanetScale MySQL. Porting to Postgres means rewriting the storage layer,
for data that is disposable (tunnel ids/tokens/cert jobs) and tiny (a few rows per
client, plus one CA row).

| Alternative | Verdict |
| --- | --- |
| Host PostgreSQL 18 (`10.0.0.10:5432`) | needs a storage-layer fork; no benefit for rows that are cheap to lose |
| Separate MySQL Deployment + Service + TLS | more moving parts for one consumer; the server requires verified TLS for non-loopback connections, which the sidecar avoids |
| PlanetScale/hosted MySQL | that is the dependency being removed |

**Cost:** the relay and its database share a lifecycle (sqlx reconnects; a MySQL
restart briefly breaks the pool), and backups are our job (`mysqldump` + `test_ca`
export). The push relay needs no database at all, so nothing else wants Postgres.

## D5 — Patch `dnsserver` for wildcard records

**Chosen:** implement RFC 1034/4592 wildcard *records* in `QueryProcessor`, with unit
tests, an integration suite, and a hardened LTO build.

**Why:** `*.relay` is the only way to resolve `<id>` and `<route>.<id>` without a
record per tunnel. The daemon supported wildcard *queries* (`dig '*.<zone>'`) but a
stored `*` record never matched a normal lookup, so the zone could not express it.

| Alternative | Verdict |
| --- | --- |
| Add a record per tunnel | the relay would have to call a DNS API on provisioning, and the daemon has no dynamic A-record mechanism (only TXT `$DYNAMIC`) |
| Delegate `relay` to another DNS | needs port 53 on an address (both are taken by this daemon) or a public provider |
| Magic DNS (`sslip.io`) | third-party resolution for our own names |

**Cost:** the change affects every zone on the daemon (standard wildcard semantics,
verified against the production zone: existing names unchanged, unknown names still
NXDOMAIN). The closest-encloser rule is delicate, which is why the tests pin it,
including the case where an existing intermediate name blocks synthesis.

## D6 — `notify.example.com` for push

**Chosen:** a separate single-label name outside the `relay` suffix.

**Why:** it is covered by the existing certificate (no new order) and it falls in the
SNI router's default branch, so the routing rule stays "everything under relay is
the relay" with no exception. `notify.relay.example.com` would have needed a
certificate for a two-label name *and* an exclusion rule inside the relay's SNI match.

**Cost:** a second top-level name (`notify`, `relay`) instead of one namespace.
Judged worth it: zero new certificates, zero router exceptions.

## D7 — Minimal fork with data-driven retargeting

**Chosen:** two commits; constants behind `SelfRelayConfig`, Firebase as plain string
resources, CA trust as one `domain-config`; retarget rewrites three files from env.

**Why:** rebases stay trivial, defaults fail safe (unwired build behaves like
upstream), and `android-sync.sh` asserts the anchors before and after so a clean-but-
silently-unwired rebase cannot be pushed.

| Alternative | Verdict |
| --- | --- |
| Gradle `buildConfigField` codegen | more build surface, more merge risk in `build.gradle.kts` |
| `google-services.json` + plugin | generated file in the tree, plugin version churn |
| Change `applicationId` | second Firebase registration and a separate install; not needed for personal use |
| Full fork maintained separately | diverges, upstream fixes never arrive |

**Cost:** no `opencode.ai/pair` deep link for our domain until `PAIR_HOST` is retargeted
and something serves `/pair` (unnecessary: QR and pairing code both work).

## D8 — A tunnel sidecar + `pair --url` (the env var does not work in the shipped CLI)

**Chosen:** a systemd user unit (`tunnel/`) holding the tunnel for port 49374, and
`opencode pair --url https://<tunnel host>` for pairing.

**Why:** the `@opentunnel/client` bundled in `opencode 2.4.1`/`2.4.3` hardcodes
`https://opentunnel.xyz` — the published binaries contain no `OPENTUNNEL_API` string
at all — so `pair --remote` can only ever provision on Anomaly's relay, and
`service set env` cannot influence it. `--url` is a documented flag and works today.

**Rejected:** upgrading opencode (2.4.3 has the same bundle); patching the binary;
`pair --remote` (always Anomaly).

**Cost:** one more long-running process (the sidecar) instead of zero. It is a user
unit with `Restart=always`, and the route is fixed so the public hostname is stable.
If a later opencode bundles the newer SDK (the one with the env fallback), remove the
sidecar and switch back to `pair --remote`.

## D9 — Stateless push relay

**Chosen:** the sealed callback URL is the registration; no database.

**Why:** the payload is already end-to-end encrypted; the relay only needs the FCM
token and `ref`, which fit in the URL. Nothing to enumerate, back up or migrate, and a
restart loses nothing.

**Cost:** rotating `SEAL_SECRET` invalidates outstanding callbacks (phones re-mint), and
a token cannot be revoked earlier than its 30-day expiry except by uninstalling the app.

## D10 — One replica, no mesh

**Chosen:** `INTERNAL_LISTEN=off`, one pod pinned to `node-a`.

**Why:** the mesh exists to spread bridges across regions; there is one site and one
laptop. A second replica would need shared state and internal tokens for no
availability gain against a node-local PVC and a single address.

**Cost:** a relay restart drops live tunnels for a few seconds; the client reconnects
(250 ms → 30 s backoff) and the session state lives on the laptop, not the relay.
