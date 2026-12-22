#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

service_list=${1:-all}
case "$service_list" in
  # Immich is restored from its synced library instead; see linux/README.md.
  all) services="mail caldav pocket_id vaultwarden metrics_grafana metrics_vm unifi" ;;
  mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi) services=$service_list ;;
  *)
    echo "Usage: $0 [all|mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi]" >&2
    exit 64
    ;;
esac

# Staged restores need headroom. Checked here instead of at boot, so a full disk
# no longer prevents the stack from starting.
available_kb=$(df -Pk "$PWD" | awk 'NR == 2 { print $4 }')
if [ "${available_kb:-0}" -lt 10485760 ]; then
  echo "Less than 10 GiB is available for staged restores." >&2
  exit 1
fi

set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a

: "${FILEN_EMAIL:?set FILEN_EMAIL in ../.env.secrets}"
: "${FILEN_PASSWORD:?set FILEN_PASSWORD in ../.env.secrets}"
: "${FILEN_API_KEY:?set FILEN_API_KEY in ../.env.secrets}"

rclone_image=${RCLONE_IMAGE:-docker.io/rclone/rclone:latest}
restore_dir="$PWD/restore/filen"
mkdir -p "$restore_dir"

mount_target=$(findmnt -nr -o TARGET -T "$PWD")
mount_root=$(findmnt -nr -o FSROOT -T "$PWD")
host_restore="${mount_root}${restore_dir#"$mount_target"}"

obscured_password=$(
  podman run --rm "$rclone_image" obscure "$FILEN_PASSWORD"
)
obscured_api_key=$(
  podman run --rm "$rclone_image" obscure "$FILEN_API_KEY"
)

run_rclone() {
  podman run --rm \
    --env RCLONE_CONFIG_FILEN_TYPE=filen \
    --env RCLONE_CONFIG_FILEN_EMAIL="$FILEN_EMAIL" \
    --env RCLONE_CONFIG_FILEN_PASSWORD="$obscured_password" \
    --env RCLONE_CONFIG_FILEN_API_KEY="$obscured_api_key" \
    --volume "$host_restore:/restore:z" \
    "$rclone_image" "$@"
}

for service in $services; do
  latest=$(run_rclone lsf --files-only "filen:/backups/$service" |
    grep '^backup-.*\.tar\.gz$' |
    sort |
    tail -1)
  if [ -z "$latest" ]; then
    echo "No backup archive found for $service" >&2
    exit 1
  fi

  mkdir -p "restore/filen/$service"
  destination="restore/filen/$service/$latest"
  if [ -f "$destination" ]; then
    echo "$service: reusing $latest"
  else
    echo "$service: downloading $latest"
    run_rclone copyto "filen:/backups/$service/$latest" "/restore/$service/$latest"
  fi

  gzip -t "$destination"
  members=$(mktemp)
  trap 'rm -f "${members:-}"' EXIT INT TERM
  tar -tzf "$destination" >"$members"
  if grep -Eq '(^/|(^|/)\\.\\.(/|$))' "$members"; then
    echo "$service: unsafe path in $latest" >&2
    exit 1
  fi
  rm -f "$members"
  members=
  member_count=$(tar -tzf "$destination" | wc -l | tr -d ' ')
  echo "$service: validated $latest ($member_count members)"
done
