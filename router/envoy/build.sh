#!/bin/sh
# Build (and with `push`, publish) the envoy image. Usage: build.sh [push]
# Needs `podman login codeberg.org` (token with write:package) for push.
set -eu
cd "$(dirname "$0")"
IMAGE=${IMAGE:-codeberg.org/readefries/envoy}
TAG=${TAG:-$(date +%Y%m%d)}
GOLANG_IMAGE=${GOLANG_IMAGE:-docker.io/library/golang:1.25-alpine}
rm -rf ctx && mkdir -p ctx
# Cross-compile a static linux/arm64 binary with a throwaway golang container, so the
# image build itself needs no RUN step and works on an x86 workstation without emulation.
podman run --rm --security-opt label=disable -v "$PWD":/src -w /src "$GOLANG_IMAGE" \
  sh -c 'go mod download && GOOS=linux GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o ctx/envoy .'
podman build --platform linux/arm64 -t "$IMAGE:$TAG" -t "$IMAGE:latest" .
[ "${1:-}" = push ] && { podman push "$IMAGE:$TAG"; podman push "$IMAGE:latest"; }
echo "built $IMAGE:$TAG"
