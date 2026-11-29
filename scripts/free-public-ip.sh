#!/usr/bin/env bash
# Free 203.0.113.10:443 for the tunnel relay, in three reversible stages.
#
#   scripts/free-public-ip.sh                 # show what is on the IP (default)
#   scripts/free-public-ip.sh --stage1        # dual-listen: .178 and .220 both serve
#   scripts/free-public-ip.sh --stage2        # drop the .178 listeners (after DNS moved)
#   scripts/free-public-ip.sh --dnat          # 203.0.113.10:443 -> NodePort 30443
#   scripts/free-public-ip.sh --restore <ts>  # put back the backup from /var/backups/...
#
# Stage 1 is zero-downtime: it only ADDS a listener, so DNS can move afterwards at
# leisure. Stage 2 refuses to run while a vhost still resolves to .178.
set -euo pipefail

FROM_IP=203.0.113.10
TO_IP=203.0.113.11
SITES=/etc/nginx/sites-enabled
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP="/var/backups/opencodeselfrelay/$STAMP"
NODE_IP=10.0.0.10
NODEPORT=30443

say() { printf '%s\n' "$*"; }

files_with_from_ip() {
  grep -lE "listen[[:space:]]+${FROM_IP}:443" "$SITES"/* 2>/dev/null || true
}

cmd_inspect() {
  say "vhosts listening on ${FROM_IP}:443:"
  local f
  for f in $(files_with_from_ip); do
    say "  $(basename "$f"): $(grep -hE '^\s*server_name' "$f" | tr -s ' ' | paste -sd';' -)"
  done
  say
  say "DNS (all of these must move to ${TO_IP} before --stage2):"
  for name in $(for f in $(files_with_from_ip); do grep -hoE '^\s*server_name\s+[^;]+' "$f" | sed 's/^[[:space:]]*server_name[[:space:]]*//'; done | tr ' ' '\n' | sort -u); do
    [[ "$name" == "_" ]] && continue
    say "  $name -> $(dig +short A "$name" | paste -sd, -)"
  done
  say
  say "current rules for ${FROM_IP}:443:"
  iptables -t nat -S PREROUTING 2>/dev/null | grep -- "$FROM_IP" || say "  (none)"
}

cmd_stage1() {
  mkdir -p "$BACKUP"
  local f
  for f in $(files_with_from_ip); do
    cp -a "$f" "$BACKUP/$(basename "$f")"
    # duplicate each .178:443 listener onto .220, keeping options; skip default_server
    sed -i -E "s#^([[:space:]]*)listen[[:space:]]+${FROM_IP//./\\.}:443([^;]*);#\1listen ${FROM_IP}:443\2;\n\1listen ${TO_IP}:443\2;#" "$f"
    say "dual-listen: $(basename "$f")"
  done
  nginx -t
  systemctl reload nginx
  say
  say "backup: $BACKUP"
  say "next: point the DNS A records above at ${TO_IP}, then run --stage2"
}

cmd_stage2() {
  local f name unresolved=0
  for f in $(files_with_from_ip); do
    for name in $(grep -hoE '^\s*server_name\s+[^;]+' "$f" | sed 's/^[[:space:]]*server_name[[:space:]]*//'); do
      [[ "$name" == "_" ]] && continue
      if ! dig +short A "$name" | grep -qx "$TO_IP"; then
        say "REFUSING: $name does not resolve to ${TO_IP} yet (got: $(dig +short A "$name" | paste -sd, -))"
        unresolved=1
      fi
    done
  done
  (( unresolved == 0 )) || exit 1

  mkdir -p "$BACKUP"
  for f in $(files_with_from_ip); do
    cp -a "$f" "$BACKUP/$(basename "$f").stage2"
    sed -i -E "/^[[:space:]]*listen[[:space:]]+${FROM_IP//./\\.}:443/d" "$f"
    say "removed .178 listener: $(basename "$f")"
  done
  nginx -t
  systemctl reload nginx
  say
  say "backup: $BACKUP"
  say "443 on ${FROM_IP} is free; run --dnat"
}

cmd_dnat() {
  say "installing systemd unit for ${FROM_IP}:443 -> ${NODE_IP}:${NODEPORT}"
  install -m0644 "$(dirname "$0")/opentunnel-443-dnat.service" /etc/systemd/system/opentunnel-443-dnat.service
  systemctl daemon-reload
  systemctl enable --now opentunnel-443-dnat
  systemctl --no-pager status opentunnel-443-dnat | head -12
  say
  say "verify (needs the relay pod ready):"
  say "  openssl s_client -connect ${FROM_IP}:443 -servername tunnel.example.com </dev/null"
}

cmd_restore() {
  local ts="${1:?usage: --restore <timestamp>}"
  local dir="/var/backups/opencodeselfrelay/$ts"
  [[ -d "$dir" ]] || { say "no backup at $dir"; exit 1; }
  systemctl disable --now opentunnel-443-dnat 2>/dev/null || true
  for f in "$dir"/*; do
    b="$(basename "$f")"; b="${b%.stage2}"
    cp -a "$f" "$SITES/$b"
    say "restored $b"
  done
  nginx -t && systemctl reload nginx
}

case "${1:-}" in
  "")        cmd_inspect ;;
  --stage1)  cmd_stage1 ;;
  --stage2)  cmd_stage2 ;;
  --dnat)    cmd_dnat ;;
  --restore) shift; cmd_restore "${1:-}" ;;
  *) say "usage: $0 [--stage1|--stage2|--dnat|--restore <ts>]"; exit 2 ;;
esac
