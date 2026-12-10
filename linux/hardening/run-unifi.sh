#!/bin/sh
set -eu

cd "$(dirname "$0")"

compose=${COMPOSE_COMMAND:-$(cd ../scripts && pwd)/compose.sh}
compose_file="$PWD/compose-unifi.yaml"

for volume in config data logs run; do
  name="homelab-unifi-trial_hardening-unifi-$volume"
  podman volume inspect "$name" >/dev/null 2>&1 ||
    podman volume create "$name" >/dev/null
done
podman run --rm \
  --volume homelab-unifi-trial_hardening-unifi-config:/config \
  --volume homelab-unifi-trial_hardening-unifi-data:/data \
  --volume homelab-unifi-trial_hardening-unifi-logs:/logs \
  --volume homelab-unifi-trial_hardening-unifi-run:/run \
  --volume "$PWD/unifi-system.properties:/system.properties:ro" \
  docker.io/library/alpine:latest \
  sh -c 'cp /system.properties /data/system.properties &&
    chown -R 911:1001 /config /data /logs /run'

(
  cd ..
  "$compose" -f "$compose_file" up -d
)

attempt=0
while [ "$attempt" -lt 90 ]; do
  status=$(podman inspect hardening-unifi --format \
    '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
    2>/dev/null || echo missing)
  [ "$status" = healthy ] && break
  attempt=$((attempt + 1))
  sleep 10
done

if [ "$attempt" -eq 90 ]; then
  podman logs --tail=200 hardening-unifi-db hardening-unifi >&2 || true
  exit 1
fi

for container in hardening-unifi-db hardening-unifi; do
  podman inspect "$container" --format \
    "$container readonly={{.HostConfig.ReadonlyRootfs}} security={{json .HostConfig.SecurityOpt}} caps={{json .EffectiveCaps}} memory={{.HostConfig.Memory}}"
  if podman exec "$container" sh -c 'touch /root-unifi-trial' \
    >/dev/null 2>&1; then
    echo "$container unexpectedly wrote to its root filesystem" >&2
    exit 1
  fi
done

curl -fk https://127.0.0.1:18443/status
echo
echo "Disposable UniFi controller is ready at https://127.0.0.1:18443."
echo "MongoDB has no published port. Stop it with:"
echo "  cd linux && ./scripts/compose.sh -f hardening/compose-unifi.yaml down"
