#!/bin/sh
set -eu

cd "$(dirname "$0")"

compose=${COMPOSE_COMMAND:-$(cd ../scripts && pwd)/compose.sh}
containers="hardening-vaultwarden hardening-radicale hardening-pocket-id \
hardening-redis hardening-victoria-metrics hardening-grafana hardening-syncthing"

cleanup() {
  (
    cd ..
    "$compose" -f hardening/compose.yaml down --remove-orphans >/dev/null 2>&1
  ) || true
}
trap cleanup EXIT INT TERM

(
  cd ..
  "$compose" -f hardening/compose.yaml --env-file .env.example config >/dev/null
  "$compose" -f hardening/compose.yaml --env-file .env.example up -d
)

attempt=0
while [ "$attempt" -lt 60 ]; do
  unhealthy=
  for container in $containers; do
    status=$(podman inspect "$container" --format \
      '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
      2>/dev/null || echo missing)
    [ "$status" = healthy ] || unhealthy="$unhealthy $container=$status"
  done
  if [ -z "$unhealthy" ]; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 5
done

if [ "$attempt" -eq 60 ]; then
  echo "Disposable containers did not become healthy:$unhealthy" >&2
  for container in $containers; do
    podman logs --tail=50 "$container" >&2 2>/dev/null || true
  done
  exit 1
fi

for container in $containers; do
  no_new_privileges=$(podman inspect "$container" --format \
    '{{json .HostConfig.SecurityOpt}}')
  caps=$(podman inspect "$container" --format '{{json .EffectiveCaps}}')
  readonly=$(podman inspect "$container" --format '{{.HostConfig.ReadonlyRootfs}}')
  pids=$(podman inspect "$container" --format '{{.HostConfig.PidsLimit}}')
  memory=$(podman inspect "$container" --format '{{.HostConfig.Memory}}')
  ports=$(podman port "$container" 2>/dev/null || true)

  echo "$container security=$no_new_privileges caps=$caps readonly=$readonly pids=$pids memory=$memory"
  echo "$no_new_privileges" | grep -q no-new-privileges
  cap_count=$(printf '%s' "$caps" | jq 'length')
  [ "$cap_count" -le 3 ]
  if printf '%s' "$caps" | jq -e \
    'any(.[]; . == "CAP_NET_ADMIN" or . == "CAP_SYS_ADMIN" or . == "CAP_SYS_PTRACE")' \
    >/dev/null; then
    echo "$container has a forbidden high-risk capability" >&2
    exit 1
  fi
  [ "$readonly" = true ]
  [ "$pids" -gt 0 ]
  [ "$memory" -gt 0 ]
  [ -z "$ports" ]

  if podman exec "$container" sh -c 'touch /root-hardening-test' >/dev/null 2>&1; then
    echo "$container unexpectedly wrote to its root filesystem" >&2
    exit 1
  fi
  podman exec "$container" sh -c 'touch /tmp/hardening-test && test -f /tmp/hardening-test'
done

podman exec hardening-radicale wget -qO- http://127.0.0.1:5232/ >/dev/null
podman exec hardening-redis redis-cli ping | grep -q PONG
podman exec hardening-victoria-metrics wget -qO- http://127.0.0.1:8428/health | grep -q OK

echo "Disposable hardening dry run passed."
echo "Named test volumes were retained under the homelab-hardening-test project."
