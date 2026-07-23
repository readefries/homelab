#!/bin/sh
# Bidirectional mirror runner for the dedicated `backup` jail — companion to
# jail-backup.sh, but for data that's meant to stay a true live TWO-WAY mirror with
# Filen (e.g. a Syncthing folder also synced from other devices), not a dated,
# retained archive.
#
# Uses `rclone bisync` rather than a plain one-way `rclone sync`. A one-way sync
# was tried first and had to be abandoned: it always makes the destination match
# its source, so it "restored" files that had genuinely been deleted directly on
# Filen (or by another Syncthing device) — see jails/syncthing/README.md for the
# incident. `bisync` instead retains a listing from the prior run on both sides, so
# it can tell a real deletion (present last run, gone now) apart from "never
# existed here" and propagates new/changed/deleted files in BOTH directions.
# Genuine conflicts (same file changed on both sides since the last run) are
# resolved by newest mtime (--conflict-resolve newer).
#
# bisync needs a resync (--resync) the very first time it's pointed at a given
# name/path pair, since there's no prior listing yet to diff against — this script
# tracks that via a marker file in its --workdir (persistent per-name state; NOT
# something that needs backing up itself — worst case losing it just means the next
# run resyncs again) and only passes --resync on that first run.
#
# Always excludes Syncthing's own `.stfolder`/`.stfolder.removed-*` marker
# dirs/files — internal bookkeeping Syncthing creates in every folder it manages,
# not real synced content, so they have no business ending up in Filen.
#
# Usage: jail-sync.sh <name> <src_dir> <filen_dest>
#   name       label for logs + bisync workdir/marker key
#   src_dir    local directory to mirror (read-write — see the backup role's
#              "Mount each sync job's source data read-write" task)
#   filen_dest rclone remote path, e.g. filen:/Documents
#
# rclone auth lives in /root/.config/rclone/rclone.conf (the `filen` remote), rendered
# from the vault by the `backup` Ansible role — not baked into this script.
set -eu

NAME=${1:?usage: jail-sync.sh <name> <src_dir> <filen_dest>}
SRC=${2:?src_dir required}
DEST=${3:?filen_dest required}

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$NAME] $*"; }

WORKDIR="/var/db/rclone-bisync/${NAME}"
MARKER="${WORKDIR}/.initialized"
mkdir -p "$WORKDIR"

EXTRA_ARGS=""
if [ ! -f "$MARKER" ]; then
  log "no prior bisync state for $NAME — running the initial --resync (reconciles current state; newer wins on any name collision, nothing is deleted)"
  EXTRA_ARGS="--resync --resync-mode newer"
fi

log "bisyncing $SRC <-> $DEST"
# shellcheck disable=SC2086
rclone bisync "$SRC" "$DEST" \
  --workdir "$WORKDIR" \
  --exclude '.stfolder/**' \
  --exclude '.stfolder.removed-*/**' \
  --conflict-resolve newer \
  $EXTRA_ARGS

touch "$MARKER"
log "done"
