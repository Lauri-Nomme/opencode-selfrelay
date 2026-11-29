# 04 — The Android fork

Fork: https://github.com/YOURNAME/opencode-android, branch `selfrelay`
(one commit on `dev`).

## Why a fork is needed at all

The tunnel is fully runtime-configured: the app learns the tunnel URL from the QR
code, the pasted pairing code, or the manual host field, and the relay is just
whatever answers. Nothing in the app mentions `opentunnel.xyz`. So the tunnel needs
*no* app change.

Two things do:

1. `SessionNotifications.RELAY_URL` — a `const val` pointing at Anomaly's Cloudflare
   Worker. The app only accepts a callback URL on that exact host *and port*, so
   without the change our `notify.example.org` callback is discarded and the app sends
   without notifications.
2. `OpenCodePairingLink.isPairPage` — accepts `https://opencode.ai/pair#…` links.
   Cosmetic for us (our `pair --remote` prints JSON/links, not a pair page), but a
   one-line change keeps the fork coherent.

Plus we ship Firebase config as resources, because upstream ships none.

## The change (see `android/README.md` for the full table)

- new `SelfRelayConfig` object in `:core`, defaults = upstream values
- `RELAY_URL` and the pair-host check read from it
- new `selfrelay.xml` with the four Firebase strings, empty by default

That is 4 files, 2 of them new, zero Gradle changes.

## Why this shape survives upstream churn

- The new files never conflict: upstream does not have them.
- The two wiring edits are one line each, in code that rarely changes. When it does
  change, `scripts/android-sync.sh` fails *before* pushing, because it asserts both
  that upstream still has the anchors (`const val RELAY_URL`, `fun isPairPage`) and
  that the wiring survived the rebase.

The failure mode this avoids is the nasty one: a rebase that applies cleanly, drops
the patch silently, and produces a build that talks to Anomaly again. Assertions
turn that into a red script.

## Retargeting

`android/selfrelay.env` (gitignored) holds `NOTIFY_URL`, `PAIR_HOST` and the four
Firebase values. `scripts/android-retarget.sh` rewrites only `SelfRelayConfig.kt`
and `selfrelay.xml` — so retargeting is a data change, not a code change, and the
working tree diff of a retarget is 6 lines.

Switching to a different deployment later (new domain, new Firebase project) is
therefore: edit env → run retarget → rebuild → done. No patch surgery.

## Version pinning

The fork branch must be pushed with the upstream SHA it was built on. `git log
upstream/dev..HEAD` after a sync shows exactly one commit; the merge-base is the
upstream version the fork tracks. Record the built SHA in the release notes when
you produce an APK.

## Build verification status

The patch is reviewed against upstream `a99673e` (2026-11-28) but **not compiled
here** — this machine has no Android SDK (`/usr/lib/android-sdk` has only
`build-tools` and `platform-tools`, no platforms). First build on a machine with the
SDK, then record the result in `docs/05-operations.md`. Until then treat the fork as
untested code, not as a release.
