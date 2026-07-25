#!/usr/bin/env bash
# update-zone.sh - apply a day-to-day edit to an already-onboarded authdns
# zone: bump the SOA serial, deploy the updated zonefile, re-sign (if DNSSEC),
# and reload NSD. This is the automated equivalent of README.md's "Day-to-day
# zone edits" runbook, for zones whose git-tracked zonefile is the source of
# truth for CI-driven changes (as opposed to a live hand-edit on the primary
# jail, which is still backported into git separately per that section).
#
# Usage:
#   update-zone.sh <zone> [options]
#
# The zone must already exist in authdns_zones (vars.yaml) - use add-zone.sh
# to onboard a new one first.
#
# Options:
#   --zonefile PATH   Replace files/zones/<zone>.zone with this file before
#                       bumping the serial. Omit to just bump+redeploy the
#                       zonefile already committed in the repo.
#   --serial N         Explicit 10-digit serial instead of auto-incrementing
#                       (today's date + running counter, or the next serial
#                       if already bumped today - see authdns-zone-tool).
#   --restart          Do a full NSD restart instead of a reload. Reload is
#                       enough for content changes to an already-loaded zone
#                       (the normal case); only use --restart if something
#                       else needs a fresh process (see README.md).
#   --no-sign           Skip re-signing even if the zone is DNSSEC-enabled.
#                       Only useful if you already signed by hand.
#   --check             Pass --check through to ansible-playbook.
#   --skip-deploy        Skip the ansible-playbook step (e.g. to bump the
#                       serial and review the diff first).
#
# Requires: go, ssh (with connectivity + auth to the primary host),
# ansible-playbook (vault password available per ansible.cfg), jq.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ANSIBLE_DIR="$REPO_ROOT/jails/host-config/ansible"
VARS_YAML="$ANSIBLE_DIR/group_vars/all/vars.yaml"
ZONES_DIR="$REPO_ROOT/jails/authdns/files/zones"
TOOL_DIR="$REPO_ROOT/jails/authdns/scripts/authdns-zone-tool"
REMOTE_ZONES_DIR="/usr/local/etc/nsd/zones"

tool() { (cd "$TOOL_DIR" && go run . "$@"); }

usage() { echo "usage: $0 <zone> [--zonefile PATH] [--serial N] [--restart] [--no-sign] [--check] [--skip-deploy]" >&2; exit 1; }

[[ $# -ge 1 ]] || usage
ZONE="$1"; shift

ZONEFILE=""
SERIAL=""
RESTART=false
NO_SIGN=false
CHECK_FLAG=()
SKIP_DEPLOY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --zonefile) ZONEFILE="$2"; shift 2 ;;
    --serial) SERIAL="$2"; shift 2 ;;
    --restart) RESTART=true; shift ;;
    --no-sign) NO_SIGN=true; shift ;;
    --check) CHECK_FLAG=(--check); shift ;;
    --skip-deploy) SKIP_DEPLOY=true; shift ;;
    *) echo "unknown option: $1" >&2; usage ;;
  esac
done

LOCAL_ZONE="$ZONES_DIR/$ZONE.zone"

echo "==> Looking up $ZONE"
if [[ "$(tool zone-exists "$VARS_YAML" "$ZONE")" != "true" ]]; then
  echo "error: $ZONE not found in authdns_zones - use add-zone.sh to onboard it first" >&2
  exit 1
fi
ZONE_JSON="$(tool get-zone "$VARS_YAML" "$ZONE")"
DNSSEC="$(echo "$ZONE_JSON" | jq -r '.dnssec')"
KSK_BASENAME="$(echo "$ZONE_JSON" | jq -r '.ksk_basename')"
ZSK_BASENAME="$(echo "$ZONE_JSON" | jq -r '.zsk_basename')"

if [[ -n "$ZONEFILE" ]]; then
  echo "==> Copying $ZONEFILE -> $LOCAL_ZONE"
  cp "$ZONEFILE" "$LOCAL_ZONE"
fi
[[ -f "$LOCAL_ZONE" ]] || { echo "error: $LOCAL_ZONE doesn't exist" >&2; exit 1; }

echo "==> Bumping SOA serial"
if [[ -n "$SERIAL" ]]; then
  NEW_SERIAL="$(tool bump-serial "$LOCAL_ZONE" --serial "$SERIAL")"
else
  NEW_SERIAL="$(tool bump-serial "$LOCAL_ZONE")"
fi
echo "    new serial: $NEW_SERIAL"

PRIMARY_HOST="$(tool get-primary-host "$VARS_YAML")"

if [[ "$SKIP_DEPLOY" == true ]]; then
  echo "==> --skip-deploy: skipping ansible-playbook (zonefile edited locally, not deployed)"
else
  # --limit PRIMARY_HOST: the authdns play runs against the whole freebsd_hosts
  # group, but asgard isn't a real FreeBSD host yet (no passwordless sudo there
  # - "Missing sudo password"). Without this limit, ansible-playbook exits
  # non-zero on asgard's failure, and set -euo pipefail aborts this script
  # BEFORE it ever reaches the re-sign/reload steps below - the zonefile lands
  # on disk correctly but NSD keeps serving the previous signed zone with no
  # visible error. Hit this live on klokreparatiejoure.nl.
  echo "==> Deploying via ansible-playbook --tags authdns --limit $PRIMARY_HOST"
  (cd "$ANSIBLE_DIR" && ansible-playbook -i inventory site.yaml --tags authdns --limit "$PRIMARY_HOST" "${CHECK_FLAG[@]}")
fi

if [[ "$SKIP_DEPLOY" == false ]]; then
  if [[ "$DNSSEC" == "true" && "$NO_SIGN" == false ]]; then
    echo "==> Re-signing $ZONE on $PRIMARY_HOST ($KSK_BASENAME / $ZSK_BASENAME)"
    ssh "$PRIMARY_HOST" "sudo bastille cmd authdns sh -c 'cd $REMOTE_ZONES_DIR && ldns-signzone -p -n -o $ZONE. $ZONE.zone $KSK_BASENAME $ZSK_BASENAME'"
  fi

  if [[ "$RESTART" == true ]]; then
    echo "==> Restarting NSD on $PRIMARY_HOST"
    ssh "$PRIMARY_HOST" "sudo bastille cmd authdns service nsd restart"
  else
    echo "==> Reloading NSD on $PRIMARY_HOST"
    ssh "$PRIMARY_HOST" "sudo bastille cmd authdns service nsd reload"
  fi
fi

echo
echo "==> Done. $ZONE updated to serial $NEW_SERIAL."
