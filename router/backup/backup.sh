#!/bin/sh
# Nightly backup of the router containers' state to Filen, run by crond inside the backup
# container (see entrypoint.sh). Replaces the backup jail's router-pull.sh chain.
#
# For each line of /config/jobs.conf (name|source dir|rclone destination|retention days):
# tar the (read-only mounted) source, upload it as backup-<timestamp>.tar.gz, prune
# archives older than the retention, and touch /status/<name>.ok. Same Filen layout as the
# jail-backup.sh archives, so old and new backups sit in the same folders.
#
# A failing job is logged, alerted through ntfy (wget: this image has TLS) and does not
# stop the others; the exit code reports whether all succeeded. The heartbeat files are
# what the router-side check (router/rb5009-backup-check.rsc) reads: a job that
# stops running, or whose container is down, goes stale and alerts from there.
set -u

JOBS=${JOBS_FILE:-/config/jobs.conf}
export RCLONE_CONFIG=${RCLONE_CONFIG:-/config/rclone.conf}
TS=$(date +%Y%m%d-%H%M%S)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT INT TERM
failed=""

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$1] $2"; }

alert() { # <title> <message>
  topic=$(cat /config/ntfy-topic 2>/dev/null || true)
  [ -n "$topic" ] || { log backup "no ntfy topic, can't alert: $1: $2"; return 0; }
  wget -q -O /dev/null -T 20 --header "Title: $1" --header "Priority: urgent" \
    --post-data "$2" "https://ntfy.sh/$topic" || log backup "ntfy send failed"
}

run_job() { # <name> <src> <dest> <retention_days>
  name=$1 src=$2 dest=$3 days=$4
  [ -d "$src" ] && [ -n "$(ls -A "$src" 2>/dev/null)" ] || { log "$name" "ERROR: $src missing or empty"; return 1; }
  tarball="$WORK/$name-$TS.tar.gz"
  log "$name" "archiving $src"
  tar -C "$src" -czf "$tarball" . || { log "$name" "ERROR: tar failed"; return 1; }
  log "$name" "uploading to $dest/backup-$TS.tar.gz"
  rclone copyto "$tarball" "$dest/backup-$TS.tar.gz" || { log "$name" "ERROR: upload failed"; return 1; }
  rm -f "$tarball"
  log "$name" "pruning archives older than ${days} days"
  rclone delete --min-age "${days}d" "$dest/" || log "$name" "WARNING: prune failed"
  date > "/status/$name.ok"
  log "$name" "done"
}

while IFS='|' read -r name src dest days; do
  case $name in ''|'#'*) continue ;; esac
  run_job "$name" "$src" "$dest" "${days:-30}" || {
    failed="$failed $name"
    alert "Router backup failed: $name" "The router's backup container could not back up $name (see /log print where topics~\"container\"). Last good run: $(cat "/status/$name.ok" 2>/dev/null || echo never)"
  }
done < "$JOBS"

[ -z "$failed" ] || { log backup "FAILED:$failed"; exit 1; }
log backup "all jobs done"
