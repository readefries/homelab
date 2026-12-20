#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

set -a
# shellcheck source=/dev/null
. ./.env.example
if [ -f .env ]; then
  # shellcheck source=/dev/null
  . ./.env
fi
set +a

if [ -n "${CONTAINER_HOST:-}" ] || [ -n "${DOCKER_HOST:-}" ]; then
  smoke_host=${SMOKE_HOST:-host.containers.internal}
else
  smoke_host=${SMOKE_HOST:-127.0.0.1}
fi

base=http://${smoke_host}:${HTTP_PORT:-80}

curl --fail --silent --show-error \
  -H 'Host: edge.localhost' "$base/" | grep -q 'Linux recovery lab OK'

for host in vaultwarden.localhost caldav.localhost auth.localhost byld.localhost; do
  curl --fail --silent --show-error --output /dev/null \
    -H "Host: $host" "$base/"
done

echo "Ingress and backend smoke tests passed."
