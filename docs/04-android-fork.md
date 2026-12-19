# 04 — The Android fork

Fork: **https://github.com/Lauri-Nomme/opencode-mobile**, branch `selfrelay`, on
`anomalyco/opencode-mobile@dev` (Android lives under `android/`). The old
`anomalyco/opencode-android` repo is archived. Patches in `android/patches/`.

## Why a fork is needed

The tunnel itself is runtime-configured: the app learns the tunnel URL from the QR
code, the pairing code or the manual host field, and it never mentions
`opentunnel.xyz`. Only three things are compiled in:

1. `SessionNotifications.RELAY_URL` — a `const val` pointing at Anomaly's Worker. The
   app only accepts a callback URL on that exact host and port.
2. `OpenCodePairingLink.isPairPage` — accepts `https://opencode.ai/pair#…` links
   (cosmetic for us, but it is the same class of constant).
3. The TLS trust anchors. The relay signs tunnel hostnames with its own CA, so the app
   must trust that CA for `relay.example.com` and its subdomains.

## The two commits

| Commit | Files | What |
| --- | --- | --- |
| `feat(selfrelay): source relay hosts from SelfRelayConfig` | new `core/.../selfrelay/SelfRelayConfig.kt`, `SessionNotifications.kt`, `OpenCodePairingLink.kt`, new `app/src/main/res/values/selfrelay.xml` | relay origin and pair host come from one object whose defaults are the upstream values; Firebase strings ship empty (no Firebase app → notifications off) |
| `feat(selfrelay): trust the self-hosted relay CA for tunnel hostnames` | `app/src/main/res/xml/network_security_config.xml`, new `app/src/main/res/raw/relay_ca.pem` | a `domain-config` for `relay.example.com` (`includeSubdomains`) trusting the system anchors plus our CA |

No Gradle changes, no `google-services.json`, no new dependency, same `applicationId`.

## Retargeting is data, not code

`android/selfrelay.env` (gitignored) holds:

```
NOTIFY_URL=https://notify.example.com
TUNNEL_DOMAIN=relay.example.com
RELAY_CA_FILE=/path/to/relay-ca.pem
FIREBASE_APP_ID=… FIREBASE_SENDER_ID=… FIREBASE_API_KEY=… FIREBASE_PROJECT_ID=…
```

`scripts/android-retarget.sh` rewrites exactly three files (`SelfRelayConfig.kt`,
`selfrelay.xml`, `network_security_config.xml`) and copies the CA to
`res/raw/relay_ca.pem`. It refuses a non-https relay, a malformed domain, a CA that
is not a PEM certificate, and a half-filled Firebase block (all four values or none).
A retarget diff is 6 lines.

Extracting the CA:

```bash
kubectl -n opentunnel exec deploy/relay -c mysql -- sh -c \
  'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" --raw -N -B -e \
   "select value from opentunnel.meta where name=\"test_ca\""' \
  | sed -n '/BEGIN CERTIFICATE/,$p' > relay-ca.pem
```

## Updating to a new upstream version

```bash
scripts/android-sync.sh ~/dev/opencode-mobile-selfrelay --push --regen
```

1. `git fetch upstream dev`
2. Asserts upstream still has `const val RELAY_URL` and `fun isPairPage` — if a
   refactor moved them, the rebase would "succeed" while silently un-retargeting the
   build, so this fails first.
3. `git rebase upstream/dev`
4. Asserts the wiring survived, re-applies `selfrelay.env`, optionally regenerates the
   patches, force-pushes with `--force-with-lease`.

## Build

Needs JDK 21 and the Android SDK (compileSdk as upstream declares). **Not compiled on
this host yet** — `/usr/lib/android-sdk` has only `build-tools` and `platform-tools`.
First build:

```bash
cd ~/dev/opencode-mobile-selfrelay/android
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Installing over the official app replaces it (same package, different signing key);
uninstall one of them first. Play publishing is out of scope.

## What still talks to Anomaly

- **Developer Mode** uploads (voice logs, problem reports) →
  `opencode-voice-logs.anomalyco.workers.dev`. Unchanged; keep Developer Mode off.
- **Nothing else**: sessions, pairing, notifications and voice all go to your own
  server or to the model provider you configured on it.

## Verified build (2026-11-29)

Built and installed on the API 34 emulator on this host:

```bash
sudo apt-get install -y openjdk-17-jdk-headless        # the project targets Java 17
# SDK: platform 37.1 + build-tools 37.0.0 (AGP 9.4, compileSdk 37.1)
sdkmanager "platforms;android-37.1" "build-tools;37.0.0"
ANDROID_HOME=$HOME/android-sdk ./gradlew :app:assembleDebug
adb install -r -g app/build/outputs/apk/debug/app-debug.apk
```

The AVD is `tuya` (android-34, google_apis, x86_64) under `~/.android/avd`,
started with:

```bash
$HOME/android-sdk/emulator/emulator -avd tuya -no-window -no-audio -no-boot-anim \
  -no-snapshot -gpu swiftshader_indirect -memory 4096 -partition-size 8192 -no-metrics
```

Debug builds carry `applicationIdSuffix = ".debug"`, so the installed package is
`ai.opencode.mobilecode.debug`. That does not affect token minting (the Firebase
API key is unrestricted); it only matters if you later restrict the key to
package + SHA-1, where both packages must be listed.


## Debug vs release size

| Build | APK | Notes |
| --- | --- | --- |
| `:app:assembleDebug` | 144 MB | JIT-friendly, no R8, debug tooling, `applicationIdSuffix = .debug` |
| `:app:assembleRelease` | 71 MB unsigned / 71 MB signed | R8 + resource shrinking, no debug tooling |

The release variant is unsigned by design (CI signs it with the Play upload key), so
for sideloading sign it locally with the debug keystore:

```bash
~/android-sdk/build-tools/37.0.0/apksigner sign \
  --ks ~/.android/debug.keystore --ks-pass pass:android --key-pass pass:android \
  --ks-key-alias androiddebugkey --out app-release-signed.apk \
  app/build/outputs/apk/release/app-release-unsigned.apk
```

Install that on the phone: half the size, and its `applicationId`
(`ai.opencode.mobilecode`) matches the Firebase app exactly. Installing it replaces
the official Play app (same package, different signing key).
