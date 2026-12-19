#!/usr/bin/env bash
# Bring the fork up to the latest upstream `dev` and prove the patch is still wired.
#
#   scripts/android-sync.sh [checkout] [--push] [--regen]
#
# The fork is one small commit on top of upstream; rebasing it is the whole update.
# If upstream moved one of the anchors (RELAY_URL, isPairPage), the rebase lands but
# the fork silently stops retargeting — that is what the assertions below catch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PUSH=0; REGEN=0
args=()
for a in "$@"; do
  case "$a" in
    --push) PUSH=1 ;;
    --regen) REGEN=1 ;;
    *) args+=("$a") ;;
  esac
done
REPO="${args[0]:-$HOME/dev/opencode-mobile-selfrelay}"
CHECKOUT="$REPO/android"
SESSION="$CHECKOUT/feature/system/src/main/kotlin/ai/opencode/feature/system/notifications/SessionNotifications.kt"
PAIRING="$CHECKOUT/server/src/main/kotlin/ai/opencode/server/OpenCodePairingLink.kt"

git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || { echo "no checkout at $REPO" >&2; exit 1; }
[[ -d "$CHECKOUT" ]] || { echo "no android/ directory in $REPO" >&2; exit 1; }

cd "$REPO"
git fetch --quiet upstream dev
UP="$(git rev-parse --short upstream/dev)"

echo "upstream dev @ $UP"
# Upstream must still have the constants our patch replaces.
grep -q 'const val RELAY_URL' "$SESSION" || { echo "upstream moved RELAY_URL — update the patch by hand" >&2; exit 1; }
grep -q 'fun isPairPage' "$PAIRING" || { echo "upstream moved isPairPage — update the patch by hand" >&2; exit 1; }

if git rebase --quiet upstream/dev; then
  echo "rebased onto $UP"
else
  echo "rebase conflicted — resolve, then run: git rebase --continue && $0" >&2
  exit 1
fi

# After the rebase our wiring must still be the thing compiled.
grep -q 'RELAY_URL = SelfRelayConfig.NOTIFY_URL' "$SESSION" || { echo "wiring lost: RELAY_URL" >&2; exit 1; }
grep -q 'SelfRelayConfig.PAIR_HOST' "$PAIRING" || { echo "wiring lost: PAIR_HOST" >&2; exit 1; }
grep -q 'object SelfRelayConfig' "$CHECKOUT/core/src/main/kotlin/ai/opencode/core/selfrelay/SelfRelayConfig.kt" \
  || { echo "config file missing" >&2; exit 1; }
echo "wiring verified"

if [[ -f "$ROOT/android/selfrelay.env" ]]; then
  "$ROOT/scripts/android-retarget.sh" "$CHECKOUT"
  git add -A && git -c user.email="$(git config user.email)" commit -q -m "chore(selfrelay): retarget $(basename "$CHECKOUT")" || true
fi

if (( REGEN )); then
  rm -f "$ROOT/android/patches"/*.patch
  git format-patch --quiet -o "$ROOT/android/patches" upstream/dev
  echo "regenerated android/patches/"
fi

if (( PUSH )); then
  git push --force-with-lease origin selfrelay
  echo "pushed"
fi

git log --oneline "upstream/dev..HEAD"
