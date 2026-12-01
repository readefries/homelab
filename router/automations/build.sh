#!/bin/sh
# Build (and with `push`, publish) the automations image. Usage: build.sh [push]
# Needs `podman login codeberg.org` (token with write:package) for push.
set -eu
cd "$(dirname "$0")"
IMAGE=${IMAGE:-codeberg.org/readefries/automations}
TAG=${TAG:-$(date +%Y%m%d)}
rm -rf ctx && mkdir -p ctx/deps
cp ../../jails/automations/files/automations.py ctx/automations.py
# All pure Python, so the host's pip/uv gives arm64-correct files.
if command -v uv >/dev/null; then
  uv pip install --quiet --target ctx/deps paho-mqtt astral tzdata
else
  python3 -m pip install --quiet --target ctx/deps --no-compile paho-mqtt astral tzdata
fi
find ctx/deps -name __pycache__ -prune -exec rm -rf {} +
podman build --platform linux/arm64 -t "$IMAGE:$TAG" -t "$IMAGE:latest" .
[ "${1:-}" = push ] && { podman push "$IMAGE:$TAG"; podman push "$IMAGE:latest"; }
echo "built $IMAGE:$TAG"
