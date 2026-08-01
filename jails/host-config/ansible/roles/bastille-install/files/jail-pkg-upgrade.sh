#!/bin/sh
# Nightly `pkg upgrade` for every jail on this host, with a rollback point per jail and
# an alert when something fails.
#
# This replaces a plain `bastille pkg ALL upgrade -y` in root's crontab. That was fine
# while the jails tracked the quarterly branch — near-noise most nights. They now track
# `latest` (see pkg_branch in group_vars), which makes this an unattended rolling
# upgrade of NSD, AdGuard, Caddy and Vaultwarden.
#
# The specific hazard is not version churn, it's that FreeBSD ports have no maintainer
# scripts. Nothing migrates a changed config format, nothing handles the service across
# an upgrade; when a release needs manual intervention the port prints a pkg-message to
# stdout and that is the entire mechanism. At 03:00 under cron that goes to a logfile
# nobody reads. So: snapshot before touching anything, and shout if a jail fails.
#
# Usage: jail-pkg-upgrade.sh <zpool> [keep]
#   zpool - ZFS pool holding <pool>/bastille/jails/<jail> (zfs_pool in group_vars)
#   keep  - how many @pkg-* snapshots to retain per jail (default 7)
#
# Rollback for a jail that came back wrong:
#   bastille stop <jail>
#   zfs rollback -r <pool>/bastille/jails/<jail>@pkg-<tag>
#   bastille start <jail>

set -u

ZPOOL=${1:?usage: jail-pkg-upgrade.sh <zpool> [keep]}
KEEP=${2:-7}
TAG=$(date +%Y%m%d-%H%M%S)
NTFY=/usr/local/sbin/ntfy-alert.sh
JAILDIR=/usr/local/bastille/jails
# One jail name per line; those jails are left entirely alone (no snapshot, no
# upgrade). Rendered by Ansible from pkg_branch_exclude_jails — same list that decides
# which jails get the `latest` branch, so a held-back jail isn't silently upgraded by
# this script anyway. Missing file means "exclude nothing".
EXCLUDE_FILE=/usr/local/etc/jail-pkg-upgrade.exclude

failed=""

# Enumerate jails from the filesystem rather than `bastille list`, whose output format
# is a table that has changed between bastille versions. The directory layout is
# already load-bearing elsewhere in this role.
[ -d "$JAILDIR" ] || { echo "no $JAILDIR — nothing to do"; exit 0; }

for path in "$JAILDIR"/*; do
	[ -d "$path" ] || continue
	jail=$(basename "$path")

	if [ -f "$EXCLUDE_FILE" ] && grep -qxF "$jail" "$EXCLUDE_FILE"; then
		echo "== ${jail}: excluded, skipping"
		continue
	fi

	ds="${ZPOOL}/bastille/jails/${jail}"

	if ! zfs list -H -o name "$ds" >/dev/null 2>&1; then
		echo "== ${jail}: no dataset ${ds}, skipping (not ZFS-backed?)"
		continue
	fi

	echo "== ${jail}: snapshotting ${ds}@pkg-${TAG}"
	if ! zfs snapshot -r "${ds}@pkg-${TAG}"; then
		# No snapshot means no rollback, so don't upgrade this jail at all — an
		# unattended upgrade you can't undo is the thing this script exists to avoid.
		echo "== ${jail}: snapshot FAILED, skipping upgrade"
		failed="${failed} ${jail}(snapshot)"
		continue
	fi

	echo "== ${jail}: pkg upgrade"
	if ! bastille pkg "$jail" upgrade -y; then
		echo "== ${jail}: pkg upgrade FAILED"
		failed="${failed} ${jail}"
	fi

	# Prune oldest @pkg-* snapshots beyond $KEEP. Deliberately avoids `head -n -N`
	# and `xargs -r`, which are GNU extensions this base system doesn't have.
	snaps=$(zfs list -H -t snapshot -o name -s creation "$ds" 2>/dev/null | grep "@pkg-")
	n=$(printf '%s\n' "$snaps" | grep -c . || true)
	if [ "$n" -gt "$KEEP" ]; then
		printf '%s\n' "$snaps" | sed -n "1,$((n - KEEP))p" | while read -r snap; do
			[ -n "$snap" ] || continue
			echo "== ${jail}: pruning ${snap}"
			zfs destroy -r "$snap" || echo "== ${jail}: could not destroy ${snap}"
		done
	fi
done

if [ -n "$failed" ]; then
	msg="Failed:${failed}. Rollback points @pkg-${TAG} exist for every jail that got that far."
	echo "$msg"
	[ -x "$NTFY" ] && "$NTFY" high "jail pkg upgrade failed on $(hostname)" "$msg"
	exit 1
fi

echo "all jails upgraded cleanly (snapshots @pkg-${TAG})"
