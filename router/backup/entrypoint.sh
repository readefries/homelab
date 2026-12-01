#!/bin/sh
# Install the schedule and run crond in the foreground (logs go to the container log, which
# RouterOS keeps in its log). Time is UTC: 01:00 UTC is 02:00 or 03:00 in Amsterdam.
# `backup.sh now` (e.g. via /container/shell) runs a backup immediately.
[ "${1:-}" = now ] && exec /usr/local/bin/backup.sh
mkdir -p /etc/crontabs
echo "0 1 * * * /usr/local/bin/backup.sh >/proc/1/fd/1 2>&1" > /etc/crontabs/root
echo "[entrypoint] schedule: 01:00 UTC daily; jobs: $(grep -vc -E '^(#|$)' /config/jobs.conf 2>/dev/null || echo 0)"
# One run at start when no job has ever succeeded, so a fresh container proves itself
# without waiting for the night (and the router-side check has a heartbeat to read).
[ -z "$(ls /status 2>/dev/null)" ] && /usr/local/bin/backup.sh >/proc/1/fd/1 2>&1 &
exec crond -f -l 8
