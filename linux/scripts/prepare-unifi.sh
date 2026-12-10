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

ids=$(podman run --rm --entrypoint sh "$UNIFI_IMAGE" \
  -c 'printf "%s:%s" "$(id -u abc)" "$(id -g abc)"')
uid=${ids%%:*}
gid=${ids#*:}

case "$uid:$gid" in
  *[!0-9:]*|:*) echo "Could not determine UniFi abc UID/GID: $ids" >&2; exit 1 ;;
esac

podman unshare chown -R "$uid:$gid" \
  data/unifi-config \
  data/unifi-data \
  data/unifi-logs \
  data/unifi-run
podman unshare chmod 0600 data/unifi-data/system.properties
echo "Prepared UniFi writable mounts for abc:$uid:$gid."
