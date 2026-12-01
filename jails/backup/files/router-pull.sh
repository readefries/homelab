#!/bin/sh
# Pull a directory from the RB5009's USB disk into this jail, ready for jail-backup.sh to
# archive it. The router can't run rclone or Filen itself, so the data is fetched over
# SFTP with a dedicated, key-only `backup` user (read-only group plus ftp, restricted to
# this jail's IP; see router/rb5009-backup-user.rsc).
#
# Usage: router-pull.sh <name> <router_path>      e.g. router-pull.sh zigbee2mqtt usb1/zigbee2mqtt
# Result: /var/db/router-pull/<name>/ (a mirror: files deleted on the router disappear here)
#
# Aborts without touching the mirror when the router is unreachable or the path lists
# nothing, so an outage can never turn into an empty "good" backup. Cron chains it as
# `router-pull.sh ... && jail-backup.sh ...`, which also means a failed pull leaves the
# heartbeat stale and check-backups.sh alerts.
set -eu

NAME=${1:?usage: router-pull.sh <name> <router_path>}
RPATH=${2:?router_path required}
ROUTER=${ROUTER_HOST:-172.16.3.254}
DEST=/var/db/router-pull/$NAME

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$NAME] $*"; }

SFTP="--sftp-host $ROUTER --sftp-user backup --sftp-key-file /root/.ssh/router_backup --sftp-known-hosts-file /root/.ssh/known_hosts_router"

# shellcheck disable=SC2086
if ! rclone lsf --max-depth 1 $SFTP ":sftp:$RPATH" 2>/dev/null | grep -q .; then
  log "ERROR: nothing listed at $ROUTER:$RPATH (router down, key rejected, or empty path), not pulling"
  exit 1
fi

mkdir -p "$DEST"
log "pulling $ROUTER:$RPATH"
# RouterOS's SFTP server has no checksum command; compare size+modtime only. It also
# refuses *.json to users without the `sensitive` policy (which this one deliberately
# lacks), so those are skipped here; the zigbee2mqtt image keeps *.json.txt copies of
# the ones that matter.
# shellcheck disable=SC2086
rclone sync $SFTP --size-only --exclude '*.json' ":sftp:$RPATH" "$DEST"
log "pulled $(find "$DEST" -type f | wc -l | tr -d ' ') files"
