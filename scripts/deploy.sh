#!/usr/bin/env bash
# Apply both deployments. Secrets are created separately (see docs/02 and docs/03).
#
#   scripts/deploy.sh relay|notify|all
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K="sudo kubectl"

apply_relay() {
  $K apply -f "$ROOT/k8s/relay/00-namespace.yaml"
  $K apply -f "$ROOT/k8s/relay/11-mysql-pvc.yaml"
  $K apply -f "$ROOT/k8s/relay/20-deployment.yaml"
  $K apply -f "$ROOT/k8s/relay/30-service.yaml"
  $K -n opentunnel rollout status deploy/relay --timeout=300s
}

apply_notify() {
  $K apply -f "$ROOT/k8s/notify/00-namespace.yaml"
  $K apply -f "$ROOT/k8s/notify/20-deployment.yaml"
  $K apply -f "$ROOT/k8s/notify/30-service.yaml"
  $K -n notify rollout status deploy/notify-relay --timeout=120s
}

case "${1:-all}" in
  relay)  apply_relay ;;
  notify) apply_notify ;;
  all)    apply_relay; apply_notify ;;
  *) echo "usage: $0 relay|notify|all"; exit 2 ;;
esac
