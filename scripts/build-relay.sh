#!/usr/bin/env bash
# Build and push the tunnel relay image from an upstream checkout.
#
#   scripts/build-relay.sh [--no-push]
#
# Upstream is pinned by fetching master once and building that exact commit; the SHA
# goes into the image tag and the deployment annotation.
set -euo pipefail

SRC="${OPENTUNNEL_SRC:-$HOME/dev/opentunnel-src}"
IMG="${IMG:-registry.example.org/opentunnel/relay}"
PUSH=1
[[ "${1:-}" == "--no-push" ]] && PUSH=0

if [[ ! -d "$SRC/.git" ]]; then
  git clone https://github.com/anomalyco/opentunnel "$SRC"
fi

BRANCH="${OPENTUNNEL_BRANCH:-dev}"
git -C "$SRC" fetch --quiet origin "$BRANCH"
git -C "$SRC" checkout --quiet FETCH_HEAD
SHA="$(git -C "$SRC" rev-parse --short HEAD)"

echo "building $IMG:$SHA from $SRC @ $SHA"
${NERDCTL:-sudo nerdctl} build \
  --label "org.opencontainers.image.revision=$SHA" \
  --label "org.opencontainers.image.source=https://github.com/anomalyco/opentunnel" \
  -t "$IMG:$SHA" -t "$IMG:latest" "$SRC"

if (( PUSH )); then
  ${NERDCTL:-sudo nerdctl} push "$IMG:$SHA"
  ${NERDCTL:-sudo nerdctl} push "$IMG:latest"
fi

echo
echo "built $SHA — bump 'image:' and 'opentunnel.io/upstream-commit' in k8s/relay/20-deployment.yaml"
