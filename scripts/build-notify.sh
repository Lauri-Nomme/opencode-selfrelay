#!/usr/bin/env bash
# Build and push the notification relay image from this repo.
#
#   scripts/build-notify.sh [--no-push]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMG="${IMG:-registry.example.org/opentunnel/notify-relay}"
SHA="$(git -C "$ROOT" rev-parse --short HEAD)"
[[ -n "$(git -C "$ROOT" status --porcelain notify-relay)" ]] && SHA="$SHA-dirty"
PUSH=1
[[ "${1:-}" == "--no-push" ]] && PUSH=0

echo "building $IMG:$SHA"
${NERDCTL:-sudo nerdctl} build -t "$IMG:$SHA" -t "$IMG:latest" "$ROOT/notify-relay"

if (( PUSH )); then
  ${NERDCTL:-sudo nerdctl} push "$IMG:$SHA"
  ${NERDCTL:-sudo nerdctl} push "$IMG:latest"
fi

echo
echo "built $SHA — set the image tag in k8s/notify/20-deployment.yaml if you want it pinned"
