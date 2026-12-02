#!/bin/sh
# Build (and with `push`, publish) the shell image. Usage: build.sh [push]
# Needs `podman login codeberg.org` (token with write:package) for push, and
# qemu-user-static for the RUN step on a non-arm64 machine.
set -eu
cd "$(dirname "$0")"
IMAGE=${IMAGE:-codeberg.org/readefries/router-shell}
TAG=${TAG:-$(grep -oE 'alpine:[0-9.]+' Containerfile | cut -d: -f2)-$(date +%Y%m%d)}
podman build --platform linux/arm64 -t "$IMAGE:$TAG" .
[ "${1:-}" = push ] && podman push "$IMAGE:$TAG"
echo "built $IMAGE:$TAG"
