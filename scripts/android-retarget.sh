#!/usr/bin/env bash
# Point a fork checkout at this deployment: rewrite SelfRelayConfig.kt and the empty
# Firebase resources. Nothing else is touched, so the diff stays rebase-friendly.
#
#   scripts/android-retarget.sh ~/dev/opencode-android-selfrelay
#
# Values come from env, or from android/selfrelay.env (gitignored):
#   NOTIFY_URL=https://notify.example.org
#   PAIR_HOST=opencode.ai
#   FIREBASE_APP_ID=1:1234567890:android:abcdef
#   FIREBASE_SENDER_ID=1234567890
#   FIREBASE_API_KEY=AIza...
#   FIREBASE_PROJECT_ID=selfrelay-demo
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKOUT="${1:-$HOME/dev/opencode-android-selfrelay}"

if [[ -f "$ROOT/android/selfrelay.env" ]]; then
  set -a; . "$ROOT/android/selfrelay.env"; set +a
fi

NOTIFY_URL="${NOTIFY_URL:-https://notify.example.org}"
PAIR_HOST="${PAIR_HOST:-opencode.ai}"
FIREBASE_APP_ID="${FIREBASE_APP_ID:-}"
FIREBASE_SENDER_ID="${FIREBASE_SENDER_ID:-}"
FIREBASE_API_KEY="${FIREBASE_API_KEY:-}"
FIREBASE_PROJECT_ID="${FIREBASE_PROJECT_ID:-}"

[[ "$NOTIFY_URL" == https://* ]] || { echo "NOTIFY_URL must be https (the app rejects anything else)" >&2; exit 1; }
case "$NOTIFY_URL" in */) echo "NOTIFY_URL must not end in /" >&2; exit 1 ;; esac

values=("$FIREBASE_APP_ID" "$FIREBASE_SENDER_ID" "$FIREBASE_API_KEY" "$FIREBASE_PROJECT_ID")
nonempty=0; for v in "${values[@]}"; do [[ -n "$v" ]] && nonempty=$((nonempty + 1)); done
if (( nonempty != 0 && nonempty != 4 )); then
  echo "Firebase: set all four values, or none (none keeps notifications off)" >&2
  exit 1
fi

CONFIG="$CHECKOUT/core/src/main/kotlin/ai/opencode/core/selfrelay/SelfRelayConfig.kt"
RES="$CHECKOUT/app/src/main/res/values/selfrelay.xml"
[[ -f "$CONFIG" && -f "$RES" ]] || { echo "not a selfrelay fork checkout: $CHECKOUT" >&2; exit 1; }

sed -i -E "s#const val NOTIFY_URL = \".*\"#const val NOTIFY_URL = \"$NOTIFY_URL\"#" "$CONFIG"
sed -i -E "s#const val PAIR_HOST = \".*\"#const val PAIR_HOST = \"$PAIR_HOST\"#" "$CONFIG"

python3 - "$RES" "$FIREBASE_APP_ID" "$FIREBASE_SENDER_ID" "$FIREBASE_API_KEY" "$FIREBASE_PROJECT_ID" <<'PY'
import sys, re, pathlib
path, app_id, sender, key, project = sys.argv[1:6]
p = pathlib.Path(path)
s = p.read_text()
for name, value in (("google_app_id", app_id), ("gcm_defaultSenderId", sender),
                    ("google_api_key", key), ("project_id", project)):
    s = re.sub(rf'(<string name="{name}"[^>]*>)[^<]*(</string>)', rf'\g<1>{value}\g<2>', s)
p.write_text(s)
PY

echo "retargeted $CHECKOUT"
echo "  NOTIFY_URL = $NOTIFY_URL"
echo "  PAIR_HOST  = $PAIR_HOST"
echo "  push       = $( (( nonempty == 4 )) && echo "Firebase $FIREBASE_PROJECT_ID" || echo "disabled (no Firebase values)" )"
git -C "$CHECKOUT" --no-pager diff --stat
