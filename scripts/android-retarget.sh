#!/usr/bin/env bash
# Point a fork checkout at this deployment: rewrite SelfRelayConfig.kt, the
# Firebase resources, the trusted tunnel domain and (optionally) the relay CA.
# Nothing else is touched, so the diff stays rebase-friendly.
#
#   scripts/android-retarget.sh ~/dev/opencode-mobile-selfrelay/android
#
# Values come from env, or from android/selfrelay.env (gitignored):
#   NOTIFY_URL=https://notify.example.com
#   TUNNEL_DOMAIN=relay.example.com
#   RELAY_CA_FILE=/path/to/relay-ca.pem
#   PAIR_HOST=opencode.ai
#   FIREBASE_APP_ID=... FIREBASE_SENDER_ID=... FIREBASE_API_KEY=... FIREBASE_PROJECT_ID=...
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKOUT="${1:-$HOME/dev/opencode-mobile-selfrelay/android}"

if [[ -f "$ROOT/android/selfrelay.env" ]]; then
  set -a; . "$ROOT/android/selfrelay.env"; set +a
fi

NOTIFY_URL="${NOTIFY_URL:-https://notify.example.com}"
TUNNEL_DOMAIN="${TUNNEL_DOMAIN:-relay.example.com}"
PAIR_HOST="${PAIR_HOST:-opencode.ai}"
RELAY_CA_FILE="${RELAY_CA_FILE:-}"
FIREBASE_APP_ID="${FIREBASE_APP_ID:-}"
FIREBASE_SENDER_ID="${FIREBASE_SENDER_ID:-}"
FIREBASE_API_KEY="${FIREBASE_API_KEY:-}"
FIREBASE_PROJECT_ID="${FIREBASE_PROJECT_ID:-}"

[[ "$NOTIFY_URL" == https://* ]] || { echo "NOTIFY_URL must be https (the app rejects anything else)" >&2; exit 1; }
case "$NOTIFY_URL" in */) echo "NOTIFY_URL must not end in /" >&2; exit 1 ;; esac
[[ "$TUNNEL_DOMAIN" == *.* ]] || { echo "TUNNEL_DOMAIN must be a domain" >&2; exit 1; }

values=("$FIREBASE_APP_ID" "$FIREBASE_SENDER_ID" "$FIREBASE_API_KEY" "$FIREBASE_PROJECT_ID")
nonempty=0; for v in "${values[@]}"; do [[ -n "$v" ]] && nonempty=$((nonempty + 1)); done
if (( nonempty != 0 && nonempty != 4 )); then
  echo "Firebase: set all four values, or none (none keeps notifications off)" >&2
  exit 1
fi

CONFIG="$CHECKOUT/core/src/main/kotlin/ai/opencode/core/selfrelay/SelfRelayConfig.kt"
RES="$CHECKOUT/app/src/main/res/values/selfrelay.xml"
NSC="$CHECKOUT/app/src/main/res/xml/network_security_config.xml"
RAW="$CHECKOUT/app/src/main/res/raw/relay_ca.pem"
[[ -f "$CONFIG" && -f "$RES" && -f "$NSC" ]] || { echo "not a selfrelay fork checkout: $CHECKOUT" >&2; exit 1; }
# Upstream ships its own Firebase values; the fork keeps them in selfrelay.xml.
rm -f "$CHECKOUT/app/src/main/res/values/firebase.xml"

sed -i -E "s#const val NOTIFY_URL = \".*\"#const val NOTIFY_URL = \"$NOTIFY_URL\"#" "$CONFIG"
sed -i -E "s#const val PAIR_HOST = \".*\"#const val PAIR_HOST = \"$PAIR_HOST\"#" "$CONFIG"

python3 - "$RES" "$NSC" "$TUNNEL_DOMAIN" "$FIREBASE_APP_ID" "$FIREBASE_SENDER_ID" "$FIREBASE_API_KEY" "$FIREBASE_PROJECT_ID" <<'PY'
import sys, re, pathlib
res_path, nsc_path, domain, app_id, sender, key, project = sys.argv[1:8]

p = pathlib.Path(res_path)
s = p.read_text()
for name, value in (("google_app_id", app_id), ("gcm_defaultSenderId", sender),
                    ("google_api_key", key), ("project_id", project)):
    s = re.sub(rf'(<string name="{name}"[^>]*>)[^<]*(</string>)', rf'\g<1>{value}\g<2>', s)
p.write_text(s)

p = pathlib.Path(nsc_path)
s = p.read_text()
s = re.sub(r'(<domain includeSubdomains="true">)[^<]*(</domain>)', rf'\g<1>{domain}\g<2>', s)
p.write_text(s)
PY

if [[ -n "$RELAY_CA_FILE" ]]; then
  [[ -f "$RELAY_CA_FILE" ]] || { echo "RELAY_CA_FILE not found: $RELAY_CA_FILE" >&2; exit 1; }
  openssl x509 -in "$RELAY_CA_FILE" -noout >/dev/null 2>&1 || { echo "RELAY_CA_FILE is not a PEM certificate" >&2; exit 1; }
  mkdir -p "$(dirname "$RAW")"
  cp "$RELAY_CA_FILE" "$RAW"
fi

echo "retargeted $CHECKOUT"
echo "  NOTIFY_URL    = $NOTIFY_URL"
echo "  TUNNEL_DOMAIN = $TUNNEL_DOMAIN"
echo "  PAIR_HOST     = $PAIR_HOST"
echo "  push          = $( (( nonempty == 4 )) && echo "Firebase $FIREBASE_PROJECT_ID" || echo "disabled (no Firebase values)" )"
echo "  CA            = $( [[ -n "$RELAY_CA_FILE" ]] && echo "$RELAY_CA_FILE" || echo "unchanged (committed default)" )"
git -C "$CHECKOUT" --no-pager diff --stat
