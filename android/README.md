# android/

The fork lives at **https://github.com/YOURNAME/opencode-android**, branch
`selfrelay`, one commit on top of `anomalyco/opencode-android@dev`.

Why a fork instead of a plugin: the notification relay origin and the accepted
pair-page host are `const val`s compiled into the app. Everything else (server
address, password, pairing code) is already user input, so this is the entire
surface that has to change.

## What the fork changes

| File | Change |
| --- | --- |
| `core/.../selfrelay/SelfRelayConfig.kt` | **new** — `NOTIFY_URL`, `PAIR_HOST`, defaults identical to upstream |
| `feature/system/.../SessionNotifications.kt` | `RELAY_URL = SelfRelayConfig.NOTIFY_URL` (was the Anomaly Worker URL) |
| `server/.../OpenCodePairingLink.kt` | pair-page host compared against `SelfRelayConfig.PAIR_HOST` |
| `app/src/main/res/values/selfrelay.xml` | **new** — the four Firebase strings, empty by default |

Nothing else. In particular the tunnel is *not* hardcoded in the app: the tunnel URL
arrives from the QR/link or from the manually entered host, so `opentunnel.xyz` never
appears in the app binary.

`android/patches/0001-selfrelay-config.patch` is the same commit as a patch, for
review and for rebuilding the branch from scratch:

```bash
git clone --depth 50 https://github.com/YOURNAME/opencode-android
cd opencode-android
git remote add upstream https://github.com/anomalyco/opencode-android
git fetch upstream dev
git checkout -b selfrelay upstream/dev
git am ../opencodeselfrelay/android/patches/0001-selfrelay-config.patch
```

## Retarget (no code edits)

```bash
cp android/selfrelay.env.example android/selfrelay.env   # gitignored
$EDITOR android/selfrelay.env
scripts/android-retarget.sh ~/dev/opencode-android-selfrelay
```

`android-retarget.sh` rewrites exactly two files: the constants in
`SelfRelayConfig.kt` and the values in `selfrelay.xml`. It refuses a non-https
relay, and refuses a half-filled Firebase block (all four values or none).

## Update to a new upstream version

```bash
scripts/android-sync.sh ~/dev/opencode-android-selfrelay --push --regen
```

What it does:

1. `git fetch upstream dev`
2. Asserts upstream still has `const val RELAY_URL` and `fun isPairPage` — if a
   refactor moved them, the rebase would "succeed" while quietly un-retargeting the
   build, so this fails loudly instead.
3. `git rebase upstream/dev`
4. Asserts the wiring lines survived, re-applies `selfrelay.env`, optionally
   regenerates the patch and force-pushes with `--force-with-lease`.

When the assertions fire, the fix is small: find the new home of the constant,
update the two wiring hunks, regenerate the patch.

## Firebase (push notification) setup

1. Create a Firebase project, add an Android app with package
   `ai.opencode.mobilecode` (the fork keeps upstream's `applicationId`; change it
   only if you want the fork to install *beside* the official app, in which case
   register the new package instead).
2. Project settings → *Your apps* → the `google_app_id`, sender id, API key and
   project id go into `FIREBASE_*` in `selfrelay.env`.
3. Project settings → *Service accounts* → new private key → k8s Secret
   `notify/notify-relay` (`FCM_PROJECT_ID`, `FCM_CLIENT_EMAIL`, `FCM_PRIVATE_KEY`).
4. Rebuild the app; without the four values Firebase does not initialise and the
   app offers no notifications (same behaviour as upstream today).

The `google-services` Gradle plugin is deliberately not used: plain string
resources are what Firebase's init provider reads, and this keeps the diff to the
build files at zero.

## Build

Needs JDK 21 and the Android SDK (compileSdk as declared by upstream; 36 at the
time of writing). On this machine the SDK is not installed, so the patch is
reviewed but not compiled here — build it once and record the result:

```bash
cd ~/dev/opencode-android-selfrelay
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Play Store builds are not part of this; a sideloaded debug build is enough to use
your own relay. Note that installing over the official app replaces it (same
package, different signing key) — uninstall one first.

## What still talks to Anomaly

- **Developer Mode** uploads (voice logs and "Report a Problem" bundles) go to
  `opencode-voice-logs.anomalyco.workers.dev`. This fork does not change that;
  keep Developer Mode off. If you want it gone, the constant is
  `server/.../DeveloperModeUploads.kt` — pointing it at a host you run is a
  two-line change, but the worker's API is not public, so it needs reverse
  engineering or a replacement.
- **Model providers**: whatever the OpenCode server on your computer is configured
  with. Unchanged by this fork, and the largest data flow in the system.
