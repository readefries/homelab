#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

service_list=${1:-all}
dry_run=false
if [ "${2:-}" = "--dry-run" ]; then
  dry_run=true
elif [ -n "${2:-}" ]; then
  echo "Usage: $0 [all|mail|caldav|pocket_id|vaultwarden] [--dry-run]" >&2
  exit 64
fi

case "$service_list" in
  all) services="mail caldav pocket_id vaultwarden metrics_grafana metrics_vm immich" ;;
  mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|immich) services=$service_list ;;
  *)
    echo "Usage: $0 [all|mail|caldav|pocket_id|vaultwarden|metrics_grafana|metrics_vm|immich] [--dry-run]" >&2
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

compose_service() {
  case "$1" in
    mail) echo mail ;;
    caldav) echo radicale ;;
    pocket_id) echo pocket-id ;;
    vaultwarden) echo vaultwarden ;;
    metrics_grafana) echo grafana ;;
    metrics_vm) echo victoria-metrics ;;
    immich) echo immich-server ;;
  esac
}

data_directory() {
  case "$1" in
    mail) echo mail ;;
    caldav) echo radicale ;;
    pocket_id) echo pocket-id ;;
    vaultwarden) echo vaultwarden ;;
    metrics_grafana) echo grafana ;;
    metrics_vm) echo victoria-metrics ;;
    immich) echo immich ;;
  esac
}

stamp=$(date +%Y%m%d-%H%M%S)
stage_root="restore/staged-$stamp"
previous_root="restore/previous-$stamp"
mkdir -p "$stage_root" "$previous_root"

for service in $services; do
  archive=$(find "restore/filen/$service" -maxdepth 1 -type f \
    -name 'backup-*.tar.gz' | sort | tail -1)
  if [ -z "$archive" ]; then
    echo "No downloaded archive for $service; run restore-download.sh first." >&2
    exit 1
  fi

  mkdir -p "$stage_root/$service"
  gzip -t "$archive"
  tar -xzf "$archive" -C "$stage_root/$service"
  if [ "$service" = metrics_vm ]; then
    snapshot=$(find "$stage_root/$service" -mindepth 1 -maxdepth 1 -type d | head -1)
    if [ -z "$snapshot" ] || [ ! -d "$snapshot/data" ] || [ ! -d "$snapshot/metadata" ]; then
      echo "metrics_vm: archive does not contain a VictoriaMetrics snapshot" >&2
      exit 1
    fi
    mv "$snapshot/data" "$snapshot/metadata" "$stage_root/$service/"
    rmdir "$snapshot"
  fi
  if [ "$service" = mail ]; then
    if [ ! -d "$stage_root/mail/.getmail-state" ]; then
      echo "mail: archive has no bundled getmail state (legacy backup)" >&2
    else
      mv "$stage_root/mail/.getmail-state" "$stage_root/getmail"
    fi
  fi
  if [ "$service" = caldav ]; then
    if [ ! -d "$stage_root/caldav/.vdirsyncer-state" ]; then
      echo "caldav: archive has no bundled vdirsyncer state (legacy backup)" >&2
    else
      mv "$stage_root/caldav/.vdirsyncer-state" "$stage_root/vdirsyncer"
    fi
  fi
  if [ "$service" = immich ]; then
    # Immich refuses to boot when its expected media folders (with .immich
    # markers) are missing. Backups from the FreeBSD era excluded thumbs/,
    # encoded-video/ and upload/ entirely, so recreate the markers here —
    # newer backups already carry them.
    for folder in library thumbs encoded-video upload profile backups; do
      mkdir -p "$stage_root/immich/$folder"
      touch "$stage_root/immich/$folder/.immich"
    done
  fi
  echo "$service: staged $(du -sh "$stage_root/$service" | cut -f1) from ${archive#restore/filen/}"
done

if [ "$dry_run" = true ]; then
  echo "Dry run: all selected archives extracted and validated in $stage_root."
  exit 0
fi

compose_services=
profile_args=
for service in $services; do
  compose_services="$compose_services $(compose_service "$service")"
  [ "$service" = caldav ] && compose_services="$compose_services vdirsyncer"
  # Immich is parked behind a Compose profile; name it so its service resolves.
  if [ "$service" = immich ]; then
    profile_args="--profile immich"
  fi
done

# shellcheck disable=SC2086
./scripts/compose.sh $profile_args stop $compose_services

mount_target=$(findmnt -nr -o TARGET -T "$PWD")
mount_root=$(findmnt -nr -o FSROOT -T "$PWD")
host_linux="${mount_root}${PWD#"$mount_target"}"

move_spec=
for service in $services; do
  data=$(data_directory "$service")
  move_spec="$move_spec $service:$data"
done

# A helper handles numeric ownership left by UID-mapped rootless containers. Only
# this linux directory is mounted.
STAMP=$stamp MOVE_SPEC=$move_spec podman run --rm \
  --env STAMP \
  --env MOVE_SPEC \
  --volume "$host_linux:/workspace:z" \
  docker.io/library/alpine:latest sh -ec '
    mkdir -p "/workspace/restore/previous-$STAMP"
    for spec in $MOVE_SPEC; do
      service=${spec%%:*}
      data=${spec#*:}
      # The live directory may not exist (fresh host, wiped dataset) — only move
      # it aside when it does; the staged copy always moves in.
      if [ -d "/workspace/data/$data" ]; then
        mv "/workspace/data/$data" "/workspace/restore/previous-$STAMP/$data"
      fi
      mv "/workspace/restore/staged-$STAMP/$service" "/workspace/data/$data"
      if [ "$service" = mail ] && [ -d "/workspace/restore/staged-$STAMP/getmail" ]; then
        mv "/workspace/data/getmail" "/workspace/restore/previous-$STAMP/getmail"
        mv "/workspace/restore/staged-$STAMP/getmail" "/workspace/data/getmail"
      fi
      if [ "$service" = caldav ] && [ -d "/workspace/restore/staged-$STAMP/vdirsyncer" ]; then
        mv "/workspace/data/vdirsyncer/status" "/workspace/restore/previous-$STAMP/vdirsyncer-status"
        mv "/workspace/restore/staged-$STAMP/vdirsyncer" "/workspace/data/vdirsyncer/status"
      fi
    done
  '

# shellcheck disable=SC2086
./scripts/compose.sh $profile_args up -d --force-recreate --no-deps $compose_services

for service in $services; do
  container="$(compose_service "$service")"
  attempt=0
  while [ "$attempt" -lt 60 ]; do
    health=$(podman inspect --format \
      '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
      "$container" 2>/dev/null || true)
    if [ "$health" = healthy ] || [ "$health" = running ]; then
      echo "$service: $health"
      break
    fi
    attempt=$((attempt + 1))
    sleep 5
  done
  if [ "$attempt" -eq 60 ]; then
    echo "$service: did not become healthy" >&2
    exit 1
  fi
done

./scripts/verify-restore.sh "$service_list"

echo "Restore $stamp completed. Previous local data is in $previous_root."
