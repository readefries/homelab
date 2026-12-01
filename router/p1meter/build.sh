#!/bin/sh
# Build (and with `push`, publish) the p1meter image. Usage: build.sh [push]
# Needs `podman login codeberg.org` (token with write:package) for push.
set -eu
cd "$(dirname "$0")"
IMAGE=${IMAGE:-codeberg.org/readefries/p1meter}
TAG=${TAG:-$(date +%Y%m%d)}
rm -rf ctx && mkdir -p ctx/deps
cp ../../jails/p1meter/files/p1meter.py ctx/p1meter.py
# Both packages are pure Python, so the host's pip gives arm64-correct files.
if command -v uv >/dev/null; then
  uv pip install --quiet --target ctx/deps pyserial paho-mqtt
else
  python3 -m pip install --quiet --target ctx/deps --no-compile pyserial paho-mqtt
fi
find ctx/deps -name __pycache__ -prune -exec rm -rf {} +
podman build --platform linux/arm64 -t "$IMAGE:$TAG" -t "$IMAGE:latest" .
[ "${1:-}" = push ] && { podman push "$IMAGE:$TAG"; podman push "$IMAGE:latest"; }
echo "built $IMAGE:$TAG"
