#!/bin/sh
# Redeploy the automations container on the RB5009 with a new image tag.
#
# The router cannot change a container's image in place, so: stop the container,
# remove only the /container entry (the veth, bridge port and mounts are separate
# config and stay put, so usb1/automations keeps being mounted at /config), re-add
# the container with the new pinned tag, and start it. RouterOS pulls the image on
# start if it isn't in local storage yet.
#
# Prereq: the image is published (build.sh push; needs `podman login codeberg.org`).
#
# Usage: update.sh [tag]   # default: the tag pinned in ../rb5009-automations.rsc
# Needs access to the router's ssh (LAN-only): direct admin@172.16.3.254 from the LAN,
# otherwise via the router-shell container: ssh -J readefries@172.16.3.46 admin@172.16.3.254
set -eu
cd "$(dirname "$0")"

RSC=../rb5009-automations.rsc
TAG=${1:-$(sed -n 's/.*readefries\/automations:\([0-9]\{8\}\) .*/\1/p' "$RSC")}
[ -n "$TAG" ] || { echo "no tag given and none pinned in $RSC" >&2; exit 1; }
IMAGE=codeberg.org/readefries/automations:$TAG
# if ssh -o ConnectTimeout=5 -o BatchMode=yes admin@172.16.3.254 "/system identity print" >/dev/null 2>&1; then
  SSH="ssh admin@172.16.3.254"
# else
#   SSH="ssh -J readefries@172.16.3.46 admin@172.16.3.254"
# fi

# /container has no gettable "status"; parse the flag column of print instead
# (R = running, S = stopped, empty while pulling or missing).
status() {
  $SSH "/container print where name=automations" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ {print $2; exit}'
}

echo "==> redeploying automations as $IMAGE"
$SSH "/container stop automations" 2>/dev/null || true
i=0
while ! status | grep -q S; do
  i=$((i+1)); [ $i -lt 30 ] || { echo "container did not stop (flags=$(status))" >&2; exit 1; }
  sleep 2
done

$SSH "/container remove automations"
$SSH "/container add name=automations remote-image=$IMAGE interface=veth-automations root-dir=usb1/containers/automations mountlists=automations hostname=automations dns=9.9.9.9 start-on-boot=yes restart-policy=always logging=yes memory-high=48M comment=\"Home automations (hallway + outside light) - see router/README.md\""
$SSH "/container start automations"

i=0
while ! status | grep -q R; do
  i=$((i+1)); [ $i -lt 60 ] || { echo "container did not come up (flags=$(status))" >&2; exit 1; }
  sleep 5
done

echo "==> running; recent container logs:"
$SSH "/log print where topics~\"container\" and message~\"automations\""
$SSH "/container print"
