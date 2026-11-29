#!/usr/bin/env bash
# Post-deploy checks. Safe to run any time; exits non-zero on the first hard failure.
#
#   scripts/smoke-test.sh
set -uo pipefail

NODE=10.0.0.10
DOMAIN=tunnel.example.com
PUBLIC_IP=203.0.113.10
NOTIFY=https://notify.example.org
fails=0
ok() { printf '  ok   %s\n' "$*"; }
bad() { printf '  FAIL %s\n' "$*"; fails=$((fails + 1)); }

echo "tunnel relay"
if openssl s_client -connect "$NODE:30443" -servername "$DOMAIN" </dev/null 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -q "$DOMAIN"; then
  ok "apex certificate served on $NODE:30443 for $DOMAIN"
else
  bad "no $DOMAIN certificate on $NODE:30443 (ACME still running? see kubectl logs)"
fi

if curl -kfsS --max-time 10 --resolve "$DOMAIN:30443:$NODE" "https://$DOMAIN:30443/health" >/dev/null; then
  ok "apex /health over TLS"
else
  bad "apex /health over TLS"
fi

if iptables -t nat -S PREROUTING 2>/dev/null | grep -q "$PUBLIC_IP.*30443"; then
  if openssl s_client -connect "$PUBLIC_IP:443" -servername "$DOMAIN" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
    ok "public $PUBLIC_IP:443 reaches the relay (DNAT)"
  else
    bad "public $PUBLIC_IP:443 does not answer TLS"
  fi
else
  echo "  skip public :443 (DNAT not installed yet: scripts/free-public-ip.sh --dnat)"
fi

echo "notify relay"
# DNS may not be cut over yet; resolve locally so the check still exercises nginx + the pod.
resolve=()
if ! getent hosts notify.example.org >/dev/null 2>&1; then
  resolve=(--resolve notify.example.org:443:203.0.113.11)
fi
if curl -fsS --max-time 10 "${resolve[@]}" "$NOTIFY/health" | grep -q '"ok":true'; then
  ok "$NOTIFY/health"
else
  bad "$NOTIFY/health"
fi

ref="$(cat /proc/sys/kernel/random/uuid)"
resp="$(curl -fsS --max-time 10 "${resolve[@]}" -X POST "$NOTIFY/v2/register" -H 'content-type: application/json' \
  -d "{\"token\":\"$(openssl rand -hex 60)\",\"environment\":\"fcm\",\"ref\":\"$ref\"}" || true)"
if grep -q 'callbackURL' <<<"$resp"; then
  ok "register mints a callback"
else
  bad "register failed: ${resp:-no response}"
fi

echo "kubernetes"
sudo kubectl -n opentunnel get pods -o wide --no-headers | sed 's/^/  /'
sudo kubectl -n notify get pods -o wide --no-headers | sed 's/^/  /'

[[ $fails -eq 0 ]] && echo "all good" || { echo "$fails check(s) failed"; exit 1; }
