#!/bin/sh
# Build (and with `push`, publish) the Zigbee2MQTT image. Usage: build.sh [push]
# Needs `podman login codeberg.org` (token with write:package) for push.
set -eu
cd "$(dirname "$0")"
IMAGE=${IMAGE:-codeberg.org/readefries/zigbee2mqtt}
TAG=${TAG:-$(grep -oE 'zigbee2mqtt:[0-9.]+' Containerfile | cut -d: -f2)-$(date +%Y%m%d)}
podman build --platform linux/arm64 -t "$IMAGE:$TAG" .
[ "${1:-}" = push ] && podman push "$IMAGE:$TAG"
echo "built $IMAGE:$TAG"
