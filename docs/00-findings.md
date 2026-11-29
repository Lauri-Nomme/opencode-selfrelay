# 00 — What was audited (and what it implies)

Everything below was read from source, not from docs, and is what the replacement is
built against. Line numbers move; the quoted symbols do not.

## Clients

| Claim | Where |
| --- | --- |
| `pair --remote` embeds `@opentunnel/client` in the background service, route → `127.0.0.1:<port>`, URL `https://<route>.<tunnel hostname>` | `anomalyco/opencode` `packages/cli/src/services/remote-tunnel.ts` |
| The client is built with no options, so `OPENTUNNEL_API` is honoured | same file, `OpenTunnelClient.layer()`; `@opentunnel/client` `src/effect/client.ts` (`options.api ?? process.env.OPENTUNNEL_API ?? "https://opentunnel.xyz"`) |
| `--url` replaces the printed host and cannot be combined with `--remote` | `packages/cli/src/commands/handlers/pair.ts` |
| Env vars reach the managed service (only `XDG_STATE_HOME` is stripped) | `packages/cli/src/services/service-config.ts` (`processEnv`) |
| The relay never sees plaintext: TLS terminates in the client process | `docs/trust-boundary.md`, `docs/protocol.md` in `anomalyco/opentunnel` |
| Upstream refused a self-hosted relay flag | `anomalyco/opencode#62073` (closed `not_planned`) |

## Relay server

| Claim | Where | Consequence here |
| --- | --- | --- |
| Storage is MySQL only (`sqlx` MySQL, `AUTO_INCREMENT`, `utf8mb4`, MySQL upserts) | `crates/opentunnel-server/src/{store,migration}.rs` | the host PostgreSQL cannot be used (D4) |
| ACME refuses to issue without EAB | `crates/opentunnel-server/src/acme.rs` ("ACME_EAB_KID and ACME_EAB_HMAC_KEY are required") | Let's Encrypt unusable; ZeroSSL/GTS only — which is why the private CA is chosen (D3) |
| ACME also requires a DNS provider for DNS-01 | `acme.rs` (`CLOUDFLARE_ZONE_ID and CLOUDFLARE_API_TOKEN are required`) | one TXT record per tunnel if ACME were used |
| `ISSUER=local` signs CSRs with a CA whose key lives in the DB (`meta.test_ca`), created once | `crates/opentunnel-server/src/issuer.rs` (`LocalCa::load`, `sign`) | tunnel certificates without ACME; the CA is a backup item |
| The apex certificate can be supplied instead of issued (`TLS_CERT_FILE`) | `docs/server.md` configuration table | `relay` uses the existing public wildcard |
| The relay reads the ClientHello and replays it into rustls only for the apex | `docs/server.md` request flow, `sni.rs` | an http vhost cannot front it (D1) |
| `PROXY_PROTOCOL=true` expects a v1/v2 header on every connection | `docs/server.md` configuration table | nginx stream sends it; direct NodePort access fails |

## Notifications

| Claim | Where |
| --- | --- |
| Relay origin is a compiled constant, host **and port** checked | `opencode-android` `SessionNotifications.kt` (`RELAY_URL`, `isEncryptedCallback`) |
| `POST /v2/register {token, environment, ref}` → `{callbackURL, expiresAt}`, 3 s timeout, no redirects, fails open | same file (`mint`) |
| Callback path `/v2/notify/<sealed>`, `[A-Za-z0-9_-]{1,1024}` | same file |
| FCM payload: data-only, `opencode` key, JSON `{"v":2,"ref":…,"box":…}`, `v` must be the number 2 | `NotificationContent.kt` |
| Server body `{box}` / `{box, silent}`; `404`/`410` drops the device | `packages/core/src/push/sender.ts` |
| Box: AES-256-GCM, P-256 ECDH, HKDF (salt `ref`, info `OpenCode mobile notifications v2`), AAD `<context>:<ref>`, 2700-byte limit | `packages/core/src/push/crypto.ts`, `NotificationCrypto.kt` |
| FCM configuration is four string resources; no `google-services.json` ships | `OpenCodeMessagingService.kt`, `app/src/main/res/values/selfrelay.xml` in the fork |
| Payload is invisible to relay/Google: fixed placeholder until decrypted | `NotificationContent` |

## The local infrastructure these decisions depend on

| Fact | Evidence |
| --- | --- |
| The authoritative NS is a local C++ daemon (`~/dev/dnsserver`), zone `/var/lib/dnsserver/zone` | `pgrep -x dnsserver`, `/proc/<pid>/cmdline` |
| It supports wildcard *queries* but not wildcard *records* | `git.dnsserver/query_processor.cpp` matched only `qname` prefixes; `Zone::findRecordsByName` compared names exactly |
| Certbot uses `manual` + DNS-01 through `/etc/letsencrypt/auth.sh`, which appends to `/var/lib/dnsserver/acme.txt` served by `$DYNAMIC` | `/etc/letsencrypt/renewal/example.com.conf`, the hook scripts |
| The existing certificate covers `example.com` and `*.example.com` | `openssl x509 -ext subjectAltName` |
| nginx 1.30.6 ships `stream` only as a dynamic module, not installed | `nginx -V`, `apt-cache policy libnginx-mod-stream` |
| PostgreSQL 18.7 listens on `10.0.0.10:5432`; no MySQL is provided by the host | `ss -lntp` |
| k3s 1.36, storage class `local-path`, registry `registry.example.org` (push restricted to `10.222.0.0/16`) | `kubectl get sc`, `sites-enabled/registry.example.org` |

## Everything else that phones home

| Path | Where | Decision |
| --- | --- | --- |
| Developer Mode uploads → `opencode-voice-logs.anomalyco.workers.dev` | `server/.../DeveloperModeUploads.kt` | not replaced; keep Developer Mode off |
| `https://opencode.ai/pair#…` links | `OpenCodePairingLink.isPairPage`, App Link in the Android manifest | host made configurable; no pair page hosted |
| Model catalog `models.opencode.ai` / `models.dev` | `packages/core/src/models-dev.ts` | public data, no identifiers |
| CLI/server telemetry | none in V2 `packages/*` (site analytics only, in `services/site`) | unchanged; the 2025 issue listing `api.opencode.ai`/PostHog/honeycomb describes V1 |
| Voice calls | brokered by the user's own server (`POST /api/experimental/voice/session`), media phone↔provider | no Anomaly hop |
| iOS app | closed source; App Store label claims 5 linked categories, Google Play claims none | out of scope; Android only |

## Method and verification

- `opencode` V2, `opentunnel` and `opencode-android` read from clones; the app at
  upstream `a99673e` (2026-11-28).
- Every claim above was checked with `rg` over `packages/**/src` and
  `*/src/main/**/*.kt`, then exercised where possible:
  - relay: a real `@opentunnel/client` provisioned a tunnel through the public
    `:443` path and proxied a local server's response;
  - notify: `register`/`notify` handlers run locally and through nginx;
  - dnsserver: unit and integration suites, plus a production-zone regression check.
- Not verified: the iOS binary, and any build of the Android fork (no SDK on this
  host).
