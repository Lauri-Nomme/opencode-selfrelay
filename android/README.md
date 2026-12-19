# android/

Fork: **https://github.com/Lauri-Nomme/opencode-mobile**, branch `selfrelay`, on
`anomalyco/opencode-mobile@dev` (the Android app lives under `android/`). The old
`anomalyco/opencode-android` repo is archived. Patches in `patches/`.

## What the fork changes

| File | Change |
| --- | --- |
| `core/.../selfrelay/SelfRelayConfig.kt` | **new** — `NOTIFY_URL`, `PAIR_HOST`, defaults identical to upstream |
| `feature/system/.../SessionNotifications.kt` | `RELAY_URL = SelfRelayConfig.NOTIFY_URL` |
| `server/.../OpenCodePairingLink.kt` | pair-page host compared against `SelfRelayConfig.PAIR_HOST` |
| `app/src/main/res/values/selfrelay.xml` | **new** — the four Firebase strings, empty by default (push off) |
| `app/src/main/res/xml/network_security_config.xml` | `domain-config` for `relay.example.com` trusting the system anchors **and** `@raw/relay_ca` |
| `app/src/main/res/raw/relay_ca.pem` | **new** — the relay's CA certificate (public material) |

No Gradle changes. The tunnel itself is never hardcoded: the URL arrives from the QR,
the pairing code or the manual host field.

## Why the CA is needed

The relay signs per-tunnel certificates with its own CA (`ISSUER=local`) because the
private key has to live on the machine that terminates TLS. `*.example.com`
covers the apex; it cannot cover `<id>.relay…`. Without the anchor the app rejects
every tunnel host it connects to.

Anchors are scoped to `relay.example.com` with `includeSubdomains`, and the
system anchors are kept so the apex (public certificate) still verifies.

## Retarget

```bash
cp android/selfrelay.env.example android/selfrelay.env   # gitignored
$EDITOR android/selfrelay.env
scripts/android-retarget.sh ~/dev/opencode-mobile-selfrelay/android
```

Rewrites `SelfRelayConfig.kt`, `selfrelay.xml`, the `domain-config` in
`network_security_config.xml` and (when `RELAY_CA_FILE` is set) copies the CA to
`res/raw/relay_ca.pem`. It refuses non-https relays, malformed domains, a CA that is
not a PEM certificate, and a half-filled Firebase block.

## Update to a new upstream version

```bash
scripts/android-sync.sh ~/dev/opencode-mobile-selfrelay --push --regen
```

Fetches `upstream/dev`, asserts the anchors (`RELAY_URL`, `isPairPage`) still exist,
rebases, asserts the wiring survived, re-applies `selfrelay.env`, optionally
regenerates `patches/`, force-pushes with `--force-with-lease`. A rebase that lands
but loses the wiring fails the script instead of silently pointing the app at Anomaly.

## Firebase setup

1. Firebase project → add an Android app with package `ai.opencode.mobilecode` (the
   fork keeps upstream's `applicationId`).
2. Put `google_app_id`, sender id, API key and project id into `FIREBASE_*`.
3. Project settings → Service accounts → private key → k8s Secret
   `notify/notify-relay` (`FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`, `FCM_PRIVATE_KEY`).
4. Without the four values Firebase does not initialise and the app offers no
   notifications — same behaviour as upstream today.

## Build

```bash
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Needs JDK 21 and the Android SDK. **Not built on this host yet** (no SDK installed);
record the result in `docs/05-operations.md` after the first build. Installing over the
official app replaces it (same package, different signing key).

## What still talks to Anomaly

Developer Mode uploads (`opencode-voice-logs.anomalyco.workers.dev`), unchanged. Keep
Developer Mode off. Everything else — sessions, pairing, notifications, voice — goes
to your server or to the model provider you configured there.
