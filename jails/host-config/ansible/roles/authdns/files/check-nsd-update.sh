#!/bin/sh
# Checks Codeberg's package registry for a newer patched NSD build (nsd-freebsd,
# owner readefries) than what's currently installed in the authdns jail, and
# installs it if found. See jails/authdns/README.md's "Custom NSD build" section
# and .forgejo/workflows/build-nsd-package.yaml (repo root) for how that package
# gets built and published in the first place.
#
# This is the actual "keep an already-running jail current" mechanism, run from
# cron on each host independently — Ansible only ever runs from a laptop, not
# continuously on these hosts, so there's no other way an already-provisioned jail
# would ever pick up a newer build. Because of that, the authdns Bastillefile
# itself does nothing NSD-version-specific at all: a freshly created jail starts
# on whatever `PKG nsd` (stock, unpatched) gives it, and this same script — run
# once right after the jail is created (see the authdns role) and every night
# after — is what brings it up to the patched build. One code path, not a
# separate "just provisioned" special case.
#
# Deliberately not `pkg add`: that would register a second package claiming
# ownership of files the stock `nsd` package already owns (/usr/local/sbin/nsd and
# friends), leaving pkg's own database inconsistent about which package a later
# `pkg upgrade`/`pkg check` should trust. This extracts the built package's
# archive directly (a plain tzst tar, `tar -xf` handles it natively) and copies
# just the binaries over instead — same shape as the original from-source
# "PKG nsd seeds the user/group/rc.d script/directories, then the binaries get
# swapped in" approach, just sourcing the bytes from a pre-built artifact instead
# of compiling here.
#
# No version pin: there's no separate "stable" channel to hold back to, and the
# build workflow already fails loudly (doesn't publish anything) if the patch
# fails to apply to a new upstream release — so "latest published" and "latest
# verified-to-build-cleanly" are the same thing here.
#
# Usage: check-nsd-update.sh <zpool>

set -u

ZPOOL=${1:?usage: check-nsd-update.sh <zpool>}
JAIL=authdns
PKG_OWNER=readefries
PKG_NAME=nsd-freebsd
JAILROOT="/usr/local/bastille/jails/${JAIL}/root"
VERSION_MARKER="${JAILROOT}/usr/local/etc/nsd/.nsd-freebsd-version"
NTFY=/usr/local/sbin/ntfy-alert.sh
TAG=$(date +%Y%m%d-%H%M%S)

[ -d "$JAILROOT" ] || { echo "no ${JAIL} jail on this host, nothing to do"; exit 0; }

latest=$(fetch -qo - "https://codeberg.org/api/v1/packages/${PKG_OWNER}?type=generic" \
	| jq -r "[.[] | select(.name==\"${PKG_NAME}\")] | sort_by(.created_at) | last | .version // empty" \
	2>/dev/null)

# This config intentionally relies on a patched NSD directive
# (drop-unauthoritative). Validate with nsd-checkconf first so we can detect a
# drifted/broken binary even when the local version marker still says "latest".
conf_ok=true
if ! bastille cmd "$JAIL" nsd-checkconf /usr/local/etc/nsd/nsd.conf >/dev/null 2>&1; then
	conf_ok=false
fi

if [ -z "$latest" ]; then
	echo "could not determine latest ${PKG_NAME} version"
	if [ "$conf_ok" = false ]; then
		echo "and current NSD fails nsd-checkconf; refusing to continue"
		[ -x "$NTFY" ] && "$NTFY" high "NSD update check failed on $(hostname)" "Could not determine latest ${PKG_NAME} version, and current NSD does not accept nsd.conf (likely unpatched drop-unauthoritative mismatch)."
		exit 1
	fi
	exit 0
fi

current=""
[ -f "$VERSION_MARKER" ] && current=$(cat "$VERSION_MARKER")

if [ "$latest" = "$current" ] && [ "$conf_ok" = true ]; then
	echo "${PKG_NAME} already on latest (${current})"
	exit 0
fi

if [ "$latest" = "$current" ] && [ "$conf_ok" = false ]; then
	echo "${PKG_NAME} marker is ${current}, but nsd-checkconf fails; forcing reinstall of ${latest}"
fi

echo "updating ${PKG_NAME}: ${current:-<none>} -> ${latest}"

# Rollback point, same pattern as jail-pkg-upgrade.sh -- an unattended update you
# can't undo is exactly the thing worth avoiding here. Not fatal if it fails (this
# only touches two binaries, not a full pkg upgrade), just noted.
ds="${ZPOOL}/bastille/jails/${JAIL}"
if zfs list -H -o name "$ds" >/dev/null 2>&1; then
	zfs snapshot -r "${ds}@nsd-${TAG}" || echo "snapshot failed, continuing without a rollback point"
fi

file="${PKG_NAME}-${latest}.pkg"
url="https://codeberg.org/api/packages/${PKG_OWNER}/generic/${PKG_NAME}/${latest}/${file}"
workdir=$(mktemp -d)

if ! fetch -o "${workdir}/${file}" "$url"; then
	echo "download of ${file} failed"
	[ -x "$NTFY" ] && "$NTFY" high "NSD update failed on $(hostname)" "Could not download ${file}"
	rm -rf "$workdir"
	exit 1
fi

mkdir -p "${workdir}/extract"
if ! tar -xf "${workdir}/${file}" -C "${workdir}/extract"; then
	echo "extracting ${file} failed"
	[ -x "$NTFY" ] && "$NTFY" high "NSD update failed on $(hostname)" "Could not extract ${file}"
	rm -rf "$workdir"
	exit 1
fi

# NOT a plain `cp` over the live files: nsd is a running daemon, and overwriting
# an executable that's currently mapped/executing fails with "Text file busy" --
# confirmed the hard way, the first version of this script did exactly that, `cp`
# silently failed for nsd itself (its exit status went unchecked) while the other
# four binaries copied fine, and the follow-on restart just re-executed the same
# unreplaced file. Writing to a sibling path and renaming into place sidesteps
# this entirely: rename(2) only repoints the directory entry, so it doesn't care
# whether the target is currently open/executing -- the running process keeps
# using its already-open reference to the old (now-unlinked) inode until it
# exits, and `service nsd restart` right below is what makes it exec the new one.
for bin in nsd nsd-checkconf nsd-checkzone nsd-control nsd-control-setup; do
	if ! cp -p "${workdir}/extract/usr/local/sbin/${bin}" "${JAILROOT}/usr/local/sbin/${bin}.new"; then
		echo "staging ${bin} failed"
		[ -x "$NTFY" ] && "$NTFY" high "NSD update failed on $(hostname)" "Could not stage ${bin} from ${file}"
		rm -rf "$workdir"
		exit 1
	fi
	mv -f "${JAILROOT}/usr/local/sbin/${bin}.new" "${JAILROOT}/usr/local/sbin/${bin}"
done
echo "$latest" > "$VERSION_MARKER"
rm -rf "$workdir"

if bastille cmd "$JAIL" service nsd restart; then
	echo "nsd restarted on ${latest}"
else
	echo "service nsd restart FAILED after updating to ${latest}"
	[ -x "$NTFY" ] && "$NTFY" high "NSD restart failed on $(hostname)" "Updated to ${latest} but 'service nsd restart' failed -- check nsd.log"
	exit 1
fi
