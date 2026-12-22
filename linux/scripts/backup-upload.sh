#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

service_list=${1:-all}
case "$service_list" in
  # Immich is not archived here: its library (and Immich's own database dumps in
  # backups/) is synced by media-sync.sh (homelab-immich-sync.timer). A tar of it
  # would need a full copy of the library on the root disk.
  all) services="mail caldav pocket_id vaultwarden metrics_grafana metrics_vm unifi" ;;
  mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi) services=$service_list ;;
  *)
    echo "Usage: $0 [all|mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|unifi]" >&2
    exit 64
    ;;
esac

set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a

: "${FILEN_EMAIL:?set FILEN_EMAIL in ../.env.secrets}"
: "${FILEN_PASSWORD:?set FILEN_PASSWORD in ../.env.secrets}"
: "${FILEN_API_KEY:?set FILEN_API_KEY in ../.env.secrets}"

rclone_image=${RCLONE_IMAGE:-docker.io/rclone/rclone:latest}
mail_image=${MAIL_BACKUP_IMAGE:-localhost/homelab-mail:latest}
stamp=$(date +%Y%m%d-%H%M%S)
snapshot="backups/snapshot-$stamp"
mkdir -p "$snapshot"

mount_target=$(findmnt -nr -o TARGET -T "$PWD")
mount_root=$(findmnt -nr -o FSROOT -T "$PWD")
host_linux="${mount_root}${PWD#"$mount_target"}"

if echo " $services " | grep -q ' metrics_vm '; then
  curl --fail --silent --output /dev/null --request POST \
    "http://127.0.0.1:18428/snapshot/delete_all?authKey=$METRICS_VM_AUTH_KEY"
  curl --fail --silent --output /dev/null --request POST \
    "http://127.0.0.1:18428/snapshot/create?authKey=$METRICS_VM_AUTH_KEY"
fi

snapshot_services=
for service in $services; do
  [ "$service" = metrics_vm ] || snapshot_services="$snapshot_services $service"
done

# Intentional argument splitting: snapshot_services is a whitespace-free service list.
# shellcheck disable=SC2086
podman run --rm \
  --entrypoint python3 \
  --volume "$host_linux:/workspace:z" \
  "$mail_image" \
  /workspace/scripts/backup-snapshot.py "/workspace/$snapshot" $snapshot_services

obscured_password=$(
  podman run --rm "$rclone_image" obscure "$FILEN_PASSWORD"
)
obscured_api_key=$(
  podman run --rm "$rclone_image" obscure "$FILEN_API_KEY"
)

# Retention prunes only this script's own archives: backup-*.tar.gz directly in
# filen:/backups/<service>, older than 30 days. It must never recurse. Filters on
# modification time see a photo's original date, not its upload date, and an
# unfiltered recursive prune of filen:/backups/immich on 2026-12-19 deleted every
# photo older than 30 days from the library copy under current/. set -e means the
# prune only runs after this run's upload succeeded, so a fresh archive always
# remains.
for service in $services; do
  archive="$snapshot/backup-$stamp-$service.tar.gz"
  if [ "$service" = metrics_vm ]; then
    latest_snapshot=$(find data/victoria-metrics/snapshots -mindepth 1 -maxdepth 1 \
      -type d | sort | tail -1)
    [ -n "$latest_snapshot" ]
    tar -h -C "$(dirname "$latest_snapshot")" -czf "$archive" "$(basename "$latest_snapshot")"
  else
    tar -C "$snapshot/$service" -czf "$archive" .
  fi

  podman run --rm \
    --env RCLONE_CONFIG_FILEN_TYPE=filen \
    --env RCLONE_CONFIG_FILEN_EMAIL="$FILEN_EMAIL" \
    --env RCLONE_CONFIG_FILEN_PASSWORD="$obscured_password" \
    --env RCLONE_CONFIG_FILEN_API_KEY="$obscured_api_key" \
    --volume "$host_linux/backups:/backups:z" \
    "$rclone_image" \
    copyto "/backups/${archive#backups/}" \
      "filen:/backups/$service/backup-$stamp.tar.gz"
  podman run --rm \
    --env RCLONE_CONFIG_FILEN_TYPE=filen \
    --env RCLONE_CONFIG_FILEN_EMAIL="$FILEN_EMAIL" \
    --env RCLONE_CONFIG_FILEN_PASSWORD="$obscured_password" \
    --env RCLONE_CONFIG_FILEN_API_KEY="$obscured_api_key" \
    "$rclone_image" \
    delete --min-age 30d --max-depth 1 --include 'backup-*.tar.gz' \
      "filen:/backups/$service"
  echo "$service: uploaded backup-$stamp.tar.gz"
done

rm -rf "$snapshot"
