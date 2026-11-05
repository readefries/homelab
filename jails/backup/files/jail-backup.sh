#!/bin/sh
# Generic per-jail backup runner for the dedicated `backup` jail.
#
# Tars a source directory (a service jail's data, mounted here read-only) and uploads
# it to Filen via rclone, then prunes archives older than the retention window. The
# FreeBSD-jail equivalent of the k3s per-service backup CronJobs (backup/), minus the
# container: rclone (single Go binary) instead of the Node filen-cli, same Filen
# account and /backups/<svc>/ layout, same 30-day default retention.
#
# Usage: jail-backup.sh <name> <src_dir> <filen_dest> [retention_days]
#   name           label for logs + archive prefix (e.g. vaultwarden)
#   src_dir        directory to back up (a read-only nullfs mount of the jail's data)
#   filen_dest     rclone remote path, e.g. filen:/backups/vaultwarden
#   retention_days delete archives older than this many days (default 30)
#
# rclone auth lives in /root/.config/rclone/rclone.conf (the `filen` remote), rendered
# from the vault by the `backup` Ansible role — not baked into this script.
set -eu

NAME=${1:?usage: jail-backup.sh <name> <src_dir> <filen_dest> [retention_days]}
SRC=${2:?src_dir required}
DEST=${3:?filen_dest required}
RETENTION_DAYS=${4:-30}

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$NAME] $*"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT INT TERM
TS=$(date +%Y%m%d-%H%M%S)
SNAP="$WORK/snap"
mkdir -p "$SNAP"

log "snapshotting $SRC"
# Copy the whole data dir out of the read-only mount, then make it consistent HERE
# (we can't write into the RO source). cp of the live db+wal+shm is a coherent set;
# the checkpoint + integrity_check below turn it into a single valid db or fail loudly.
cp -a "$SRC/." "$SNAP/"

# Ephemeral/regenerable — never worth backing up.
rm -rf "$SNAP/tmp" "$SNAP/icon_cache" "$SNAP/.env.template"

# If this service uses SQLite, fold the WAL into the db copy and verify integrity so
# the archive holds one consistent, self-contained db. Filename varies per service
# (Vaultwarden's is db.sqlite3, Pocket-ID's is pocket-id.db) — glob at the top level
# of $SRC rather than hardcode one name; each backup_jobs entry's `src` should point
# directly at the directory containing the db file, same as Vaultwarden's and
# Pocket-ID's entries do (both point at their service's own "data" subdirectory).
for db in "$SNAP"/*.sqlite3 "$SNAP"/*.db; do
  [ -f "$db" ] || continue
  # Not every *.db is SQLite: zigbee2mqtt's database.db is zigbee-herdsman's
  # newline-delimited JSON. Checking it as SQLite failed every night (Sep-Nov 2026)
  # and silently stopped the z2m backup. SQLite files start with "SQLite format 3".
  if [ "$(head -c 15 "$db")" != "SQLite format 3" ]; then
    log "$(basename "$db") is not SQLite — archiving as-is"
    continue
  fi
  log "checkpointing + verifying sqlite db: $(basename "$db")"
  sqlite3 "$db" 'PRAGMA wal_checkpoint(TRUNCATE);' >/dev/null 2>&1 || true
  if ! sqlite3 "$db" 'PRAGMA integrity_check;' | grep -q '^ok$'; then
    log "ERROR: sqlite integrity_check failed on $(basename "$db") — aborting, not uploading a bad backup"
    exit 1
  fi
  rm -f "${db}-wal" "${db}-shm"
done

TARBALL="$WORK/backup-${TS}.tar.gz"
log "creating archive"
tar -C "$SNAP" -czf "$TARBALL" .

log "uploading to ${DEST}/backup-${TS}.tar.gz"
rclone copyto "$TARBALL" "${DEST}/backup-${TS}.tar.gz"

log "pruning archives older than ${RETENTION_DAYS} days"
rclone delete --min-age "${RETENTION_DAYS}d" "${DEST}/"

# Dead-man's-switch heartbeat for the `alerting` role's check-backups.sh — a stale
# (or missing) timestamp here means this job hasn't completed successfully in a
# while, which is the actual failure mode worth paging on (a silently broken cron
# entry, rclone auth expiring, etc. never shows up any other way).
mkdir -p /var/db/backup-heartbeat
touch "/var/db/backup-heartbeat/${NAME}.ok"

log "done"
