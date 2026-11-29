# 00 — What was audited

Everything below was read from source, not from docs, and is what the replacement is
built against. Line numbers move; the quoted symbols do not.

## Clients

| Claim | Where |
| --- | --- |
| `pair --remote` embeds `@opentunnel/client` in the background service, route → `127.0.0.1:<port>`, URL `https://<route>.<tunnel hostname>` | `anomalyco/opencode` `packages/cli/src/services/remote-tunnel.ts` (`run`, `ensure`, `hostname`) |
| The client is constructed with no options, so `OPENTUNNEL_API` is honoured | same file, `OpenTunnelClient.layer()`; `@opentunnel/client` `src/effect/client.ts` (`options.api ?? process.env.OPENTUNNEL_API ?? "https://opentunnel.xyz"`) |
| `--url` replaces the printed host and cannot be combined with `--remote` | `packages/cli/src/commands/handlers/pair.ts` (`pairingURLs`, the `--remote cannot be combined with --url` error) |
| Env vars are passed through to the managed service (only `XDG_STATE_HOME` is stripped) | `packages/cli/src/services/service-config.ts` (`processEnv`) |
| The relay never sees plaintext: TLS terminates in the client process | `docs/trust-boundary.md` and `docs/protocol.md` in `anomalyco/opentunnel`; `remote-tunnel.ts` targets `127.0.0.1` |
| Relay metadata: SNI, visitor `peer`, ALPN, token, claimed routes, CSR, byte/timing | `docs/protocol.md` (`attach`, `open` frames), `docs/server.md` |
| Upstream refused a self-hosted relay flag | `anomalyco/opencode#62073` (closed `not_planned`; the maintainer answer is "run your own tunnel and use `--url`") |

## Notifications

| Claim | Where |
| --- | --- |
| Relay origin is a compiled constant, host+port checked | `opencode-android` `feature/system/.../SessionNotifications.kt` (`RELAY_URL`, `isEncryptedCallback`) |
| `POST /v2/register {token, environment, ref}` → `{callbackURL, expiresAt}`, 3 s timeout, no redirects, fails open | same file (`mint`) |
| Callback shape `/v2/notify/<sealed>`, sealed `[A-Za-z0-9_-]{1,1024}` | same file (`isEncryptedCallback`) |
| FCM payload is data-only, `opencode` key, JSON `{"v":2,"ref":…,"box":…}`, `v` must be the number 2 | `feature/system/.../NotificationContent.kt` (`Envelope.from`, `ENVELOPE_KEY`) |
| Push body: `{box}` or `{box, silent}`; `404`/`410` makes the server drop the device | `anomalyco/opencode` `packages/core/src/push/sender.ts` (`post`, `removeGone`) |
| Box = AES-256-GCM, P-256 ECDH, HKDF-SHA256 (salt `ref`, info `OpenCode mobile notifications v2`), AAD `<context>:<ref>`, 2700-byte limit | `packages/core/src/push/crypto.ts`; app side `NotificationCrypto.kt` |
| Only public keys cross the phone→server pairing call | `SessionNotifications.prepareCallback` → `OpenCodeClient.pairNotificationPreview`; `NotificationKeysClient` (`prepare`/`establish`) |
| FCM configuration is four string resources; no `google-services.json` ships | `feature/system/.../OpenCodeMessagingService.kt` (`isConfigured`), `AGENTS.md` |
| Payload is invisible to the relay/Google: fixed "OpenCode / New activity" placeholder, verified payload only after decryption | `NotificationContent` (`placeholder`, `verifiedPayload`), `docs/parity/system.md` |

## Everything else that phones home

| Path | Where | Decision |
| --- | --- | --- |
| Developer Mode uploads (voice logs, problem reports) → `opencode-voice-logs.anomalyco.workers.dev` | `server/.../DeveloperModeUploads.kt` | not replaced; documented as "keep Developer Mode off" |
| `https://opencode.ai/pair#…` links | `server/.../OpenCodePairingLink.kt` (`isPairPage`); App Link in `app/src/main/AndroidManifest.xml` | host made configurable; we do not host a pair page |
| Model catalog `models.opencode.ai` / `models.dev` | `packages/ai`, `packages/core/src/models-dev.ts` | public data, no identifiers; unchanged |
| CLI/server telemetry | none in V2 `packages/*` (only site analytics in `services/site`) | the 2025 issue listing `api.opencode.ai`/PostHog/Honeycomb describes V1 and is stale |
| Voice calls | brokered by the user's own server (`POST /api/experimental/voice/session`), media phone↔provider with the server's provider key | no Anomaly hop; unchanged |
| iOS app | closed source (`opencode-ios` is not public); App Store label claims 5 linked data categories while Google Play claims none | out of scope; the fork targets Android only |

## Method

- `opencode` V2 and `opentunnel` read from `git clone` of the upstream repos; the
  app read from `anomalyco/opencode-android` at `a99673e` (2026-11-28).
- Behaviour confirmed with `rg` over `packages/**/src` and `*/src/main/**/*.kt`,
  then by running the paths where possible (notify-relay `register`/`notify`
  handlers exercised locally, see `docs/05-operations.md`).
- Not verified: the iOS binary, and any build of the Android fork (no SDK on this
  host yet).
