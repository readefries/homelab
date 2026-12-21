#!/bin/sh
# Incremental, versioned sync of a large directory (the Immich library) to Filen.
#
# Usage: media-sync.sh <name> <src_dir> <filen_dest> [exclude...]
#   name        label for logs and the status file (e.g. immich)
#   src_dir     directory to back up, mounted read-only into the rclone container
#   filen_dest  rclone base, e.g. filen:/backups/immich
#   exclude...  rclone --exclude patterns, relative to src_dir (e.g. 'thumbs/**')
#
# Environment:
#   RETENTION_DAYS      keep superseded versions this long (default 30)
#   MIN_ENTRIES         refuse if src has fewer top-level entries (default 1)
#   REQUIRE_MOUNT       refuse unless src lives on the filesystem mounted here
#   MAX_SHRINK_PERCENT  refuse if src has this much fewer files than the remote
#                       copy (default 5)
#   ALLOW_SHRINK=1      override that refusal once, after checking it is intended
#   DRY_RUN=1           pass --dry-run to every rclone call that writes
#
# Layout on Filen (the same as the old FreeBSD jail-sync.sh, so its copy is reused):
#   <dest>/current/                   mirror of src
#   <dest>/versions/<YYYYMMDD-HHMMSS>/ what that run deleted or overwrote in current/
#
# Two lessons are built in:
#
# 1. `rclone sync` mirrors deletions. --backup-dir turns each deletion into a move
#    to versions/<stamp>/, and the guards below refuse to run when src looks
#    unmounted, empty or much smaller than the remote copy.
#
# 2. Retention never filters on file age. rclone's --min-age reads each file's
#    modification time, which for a photo is the date it was taken, not when it
#    was backed up. `rclone delete --min-age 30d` over the Immich backup deleted
#    every photo older than 30 days on 2026-12-19, and the old jail-sync.sh
#    pruned versions/ the same way, which drops a photo deleted today at the next
#    run. Retention here removes whole versions/<stamp>/ folders whose NAME is
#    older than RETENTION_DAYS, and touches nothing else.
set -eu

cd "$(dirname "$0")/.."

name=${1:?usage: media-sync.sh <name> <src_dir> <filen_dest> [exclude...]}
src=${2:?src_dir required}
dest=${3:?filen_dest required}
shift 3

retention_days=${RETENTION_DAYS:-30}
min_entries=${MIN_ENTRIES:-1}
max_shrink=${MAX_SHRINK_PERCENT:-5}
dry_run=
[ "${DRY_RUN:-0}" = 1 ] && dry_run=--dry-run

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$name] $*"; }
fail() { log "ERROR: $*"; exit 1; }

case "$dest" in
  filen:/backups/?*) ;;
  *) fail "destination $dest is not below filen:/backups/" ;;
esac
dest=${dest%/}

# --- guards on the source ---------------------------------------------------
[ -d "$src" ] || fail "source $src does not exist; refusing to sync"
if [ -n "${REQUIRE_MOUNT:-}" ]; then
  fs=$(findmnt -n -o TARGET -T "$src")
  [ "$fs" = "$REQUIRE_MOUNT" ] ||
    fail "source $src is on $fs, not on $REQUIRE_MOUNT (volume not mounted?); refusing"
fi
entries=$(find "$src" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
[ "$entries" -ge "$min_entries" ] ||
  fail "source $src has $entries top-level entries, expected >= $min_entries; refusing"

# --- rclone in a container, Filen credentials from ../.env.secrets ----------
set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a
: "${FILEN_EMAIL:?set FILEN_EMAIL in ../.env.secrets}"
: "${FILEN_PASSWORD:?set FILEN_PASSWORD in ../.env.secrets}"
: "${FILEN_API_KEY:?set FILEN_API_KEY in ../.env.secrets}"

rclone_image=${RCLONE_IMAGE:-docker.io/rclone/rclone:latest}
obscured_password=$(podman run --rm "$rclone_image" obscure "$FILEN_PASSWORD")
obscured_api_key=$(podman run --rm "$rclone_image" obscure "$FILEN_API_KEY")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM
# One pattern per line: a pattern with spaces survives, unlike a split string.
: >"$work/excludes"
for pattern in "$@"; do printf '%s\n' "$pattern" >>"$work/excludes"; done

src_abs=$(cd "$src" && pwd -P)
rclone() {
  podman run --rm \
    --env RCLONE_CONFIG_FILEN_TYPE=filen \
    --env RCLONE_CONFIG_FILEN_EMAIL="$FILEN_EMAIL" \
    --env RCLONE_CONFIG_FILEN_PASSWORD="$obscured_password" \
    --env RCLONE_CONFIG_FILEN_API_KEY="$obscured_api_key" \
    --volume "$src_abs:/src:ro" \
    --volume "$work:/work:ro" \
    "$rclone_image" "$@"
}
file_count() { # <path>: number of files rclone would compare, excludes applied
  rclone size --json --exclude-from /work/excludes "$1" |
    sed -n 's/.*"count":\([0-9]*\).*/\1/p'
}

# --- guard against a source that shrank -------------------------------------
local_count=$(file_count /src)
[ -n "$local_count" ] || fail "could not count the files in $src"
# A failed listing must not read as "no backup yet": that would skip the guard.
# rclone exits 3 for "directory not found", the only case that means no backup.
rc=0
top=$(rclone lsf --dirs-only "$dest" 2>/dev/null) || rc=$?
if [ "$rc" -eq 0 ] && printf '%s\n' "$top" | grep -qx 'current/'; then
  remote_count=$(file_count "$dest/current")
  [ -n "$remote_count" ] || fail "could not count the files in $dest/current"
elif [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]; then
  remote_count=0
else
  fail "could not list $dest (rclone exit $rc)"
fi
log "source has $local_count files, $dest/current has $remote_count"
if [ "$remote_count" -gt 0 ] &&
  [ $((local_count * 100)) -lt $((remote_count * (100 - max_shrink))) ]; then
  if [ "${ALLOW_SHRINK:-0}" = 1 ]; then
    log "source is more than $max_shrink% smaller than the backup; ALLOW_SHRINK=1 set, continuing"
  else
    fail "source has $local_count files, the backup $remote_count: more than $max_shrink% would move to versions/. Check $src; rerun with ALLOW_SHRINK=1 if this is intended."
  fi
fi

# --- sync, moving every deletion or overwrite into versions/<stamp>/ --------
stamp=$(date +%Y%m%d-%H%M%S)
log "syncing $src -> $dest/current (versions: versions/$stamp)"
rclone sync /src "$dest/current" $dry_run \
  --backup-dir "$dest/versions/$stamp" \
  --exclude-from /work/excludes \
  --transfers 4 \
  --checkers 8 \
  --retries 3 \
  --low-level-retries 10 \
  --stats-one-line \
  --stats 5m

# --- retention: whole versions/<stamp>/ folders, by folder name only --------
cutoff=$(date -d "-$retention_days days" +%Y%m%d)
rclone lsf --dirs-only "$dest/versions" 2>/dev/null | while read -r folder; do
  folder=${folder%/}
  case "$folder" in
    [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;;
    *) log "leaving versions/$folder alone: not a <YYYYMMDD-HHMMSS> folder"; continue ;;
  esac
  if [ "${folder%%-*}" -lt "$cutoff" ]; then
    log "pruning versions/$folder (older than $retention_days days)"
    rclone purge $dry_run "$dest/versions/$folder"
  fi
done

if [ -z "$dry_run" ]; then
  mkdir -p data/backup-status
  date '+%Y-%m-%dT%H:%M:%S%z' >"data/backup-status/$name-sync.ok"
fi
log "done"
