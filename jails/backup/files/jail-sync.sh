#!/bin/sh
# Incremental directory sync to Filen, for data too large to tar.
#
# The sibling of jail-backup.sh, NOT a replacement. jail-backup.sh cp -a's a source into
# a tmpdir, tars it and uploads the archive — correct for a Radicale collection or a
# Vaultwarden sqlite db (small, and the tar is what makes it a consistent point-in-time
# unit), and fatal for a photo library: it would need 22 G+ of scratch space and re-upload
# the entire archive every night. This streams file-by-file and transfers only what
# changed.
#
# Usage: jail-sync.sh <name> <src_dir> <filen_dest> [retention_days] [min_entries] [exclude...]
#   name           label for logs + heartbeat (e.g. immich)
#   src_dir        directory to sync (a read-only nullfs mount of the data)
#   filen_dest     rclone remote base, e.g. filen:/backups/immich
#   retention_days how long superseded versions are kept (default 30)
#   min_entries    refuse to run if src has fewer than this many entries (default 1)
#   exclude...     any further args are rclone --exclude patterns
#
# On excludes: back up what cannot be recreated, not everything. For Immich that means
# skipping thumbs/ and encoded-video/, which Immich regenerates from the originals via
# Administration -> Jobs. They are only ~18% of the bytes but ~64% of the FILE COUNT, and
# the recurring cost of a sync scales with files-to-compare rather than bytes-transferred
# — so excluding them mostly buys a cheaper nightly run, and secondarily buys quota.
# The trade is CPU time on restore, never lost data.
#
# rclone auth lives in /root/.config/rclone/rclone.conf (the `filen` remote), rendered
# from the vault by the `backup` Ansible role — not baked into this script.
set -eu

NAME=${1:?usage: jail-sync.sh <name> <src_dir> <filen_dest> [retention_days] [min_entries] [exclude...]}
SRC=${2:?src_dir required}
DEST=${3:?filen_dest required}
RETENTION_DAYS=${4:-30}
MIN_ENTRIES=${5:-1}
[ $# -ge 5 ] && shift 5 || shift $#

# Remaining args are exclude patterns. Written to a file for --exclude-from rather than
# expanded into repeated --exclude flags: POSIX sh has no arrays, so building those flags
# as a string would re-split on IFS and mangle any pattern containing a space.
EXCLUDE_FILE=$(mktemp)
trap 'rm -f "$EXCLUDE_FILE"' EXIT INT TERM
for p in "$@"; do printf '%s\n' "$p" >>"$EXCLUDE_FILE"; done

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$NAME] $*"; }

TS=$(date +%Y%m%d-%H%M%S)
CURRENT="${DEST}/current"
VERSIONS="${DEST}/versions/${TS}"

# ---------------------------------------------------------------- the empty-source guard
#
# This is the most dangerous failure mode in the whole script and the reason it exists as
# a named check rather than a comment. `rclone sync` makes the destination match the
# source: if SRC is empty or unmounted, a "successful" sync empties the remote copy too.
#
# That is not hypothetical here. SRC is a nullfs mount of a dataset owned by another
# service; an unmounted dataset, a failover that moved the data to the other host, or a
# jail restarted without its fstab all present as "the directory is there and empty".
# --backup-dir below means even that case is recoverable rather than destructive, but the
# right answer is to refuse and page, not to quietly upload nothing.
if [ ! -d "$SRC" ]; then
  log "ERROR: source $SRC does not exist — refusing to sync (would empty $CURRENT)"
  exit 1
fi

entries=$(find "$SRC" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
if [ "$entries" -lt "$MIN_ENTRIES" ]; then
  log "ERROR: source $SRC has $entries entries, expected >= $MIN_ENTRIES."
  log "Refusing to sync — this looks like an unmounted or failed-over dataset,"
  log "and syncing it would empty $CURRENT. Check the mount before re-running."
  exit 1
fi

log "syncing $SRC -> $CURRENT ($entries top-level entries)"

# --backup-dir is what makes this a BACKUP rather than a mirror. Without it, `rclone sync`
# propagates deletions: delete a photo in Immich and the next run deletes it from Filen,
# so the copy that is supposed to protect against mistakes faithfully reproduces them.
# With it, anything deleted or overwritten is MOVED into versions/<timestamp>/ instead,
# which is what makes "restore what it looked like before" possible at all.
#
# --transfers/--checkers kept modest deliberately: this shares a domestic uplink with
# everything else these hosts serve, and the first run is a full 20 G+ upload.
rclone sync "$SRC" "$CURRENT" \
  --backup-dir "$VERSIONS" \
  --exclude-from "$EXCLUDE_FILE" \
  --transfers 4 \
  --checkers 8 \
  --retries 3 \
  --low-level-retries 10 \
  --stats-one-line \
  --stats 5m

log "pruning versions older than ${RETENTION_DAYS} days"
rclone delete --min-age "${RETENTION_DAYS}d" "${DEST}/versions/" || true
# Files go first, then the now-empty dated directories they lived in.
rclone rmdirs --leave-root "${DEST}/versions/" || true

# Dead-man's-switch heartbeat, same mechanism and same directory as jail-backup.sh so the
# alerting role's check-backups.sh covers both job types identically. Touched only on
# success — every failure path above exits non-zero before reaching here, which is the
# point: a job that stops working goes stale and pages.
mkdir -p /var/db/backup-heartbeat
touch "/var/db/backup-heartbeat/${NAME}.ok"

log "done"
