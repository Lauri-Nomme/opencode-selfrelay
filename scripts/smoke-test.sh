#!/usr/bin/env bash
# Post-deploy checks. Safe to run any time; exits non-zero on the first hard failure.
#
#   scripts/smoke-test.sh
set -uo pipefail

RELAY=relay.example.com
RELAY_IP=203.0.113.10
NOTIFY=notify.example.com
NOTIFY_IP=203.0.113.11
fails=0
ok() { printf '  ok   %s\n' "$*"; }
bad() { printf '  FAIL %s\n' "$*"; fails=$((fails + 1)); }

resolve=()
getent hosts "$NOTIFY" >/dev/null 2>&1 || resolve=(--resolve "$NOTIFY:443:$NOTIFY_IP")
resolve_relay=()
getent hosts "$RELAY" >/dev/null 2>&1 || resolve_relay=(--resolve "$RELAY:443:$RELAY_IP")

echo "tunnel relay"
if curl -fsS --max-time 10 "${resolve_relay[@]}" "https://$RELAY/health" | grep -q '"ok":true'; then
  ok "$RELAY/health (apex certificate: existing *.example.com)"
else
  bad "$RELAY/health"
fi

if openssl s_client -connect "$RELAY_IP:443" -servername "$RELAY" </dev/null 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -q "example.com"; then
  ok "SNI router passes $RELAY through to the relay"
else
  bad "no certificate for $RELAY on $RELAY_IP:443"
fi

if dig +short A "probe.$RELAY" | grep -qx "$RELAY_IP"; then
  ok "wildcard DNS for *.$RELAY"
else
  bad "wildcard DNS for *.$RELAY (got: $(dig +short A "probe.$RELAY" | paste -sd, -))"
fi

echo "notify relay"
if curl -fsS --max-time 10 "${resolve[@]}" "https://$NOTIFY/health" | grep -q '"ok":true'; then
  ok "$NOTIFY/health"
else
  bad "$NOTIFY/health"
fi

ref="$(cat /proc/sys/kernel/random/uuid)"
resp="$(curl -fsS --max-time 10 "${resolve[@]}" -X POST "https://$NOTIFY/v2/register" -H 'content-type: application/json' \
  -d "{\"token\":\"$(openssl rand -hex 60)\",\"environment\":\"fcm\",\"ref\":\"$ref\"}" || true)"
if grep -q "\"callbackURL\":\"https://$NOTIFY/v2/notify/" <<<"$resp"; then
  ok "register mints a callback on $NOTIFY"
else
  bad "register failed: ${resp:-no response}"
fi

echo "kubernetes"
sudo kubectl -n opentunnel get pods -o wide --no-headers | sed 's/^/  /'
sudo kubectl -n notify get pods -o wide --no-headers | sed 's/^/  /'

[[ $fails -eq 0 ]] && echo "all good" || { echo "$fails check(s) failed"; exit 1; }
