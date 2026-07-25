#!/usr/bin/env bash
# add-zone.sh - onboard a brand-new zone into authdns end-to-end, the same
# steps documented by hand in jails/authdns/README.md's "Adding a new zone"
# section: rewrite SOA/NS (TransIP delegation pattern by default), generate a
# fresh KSK/ZSK pair on the primary jail, vault-encrypt the private halves,
# wire vars.yaml/vault.yaml/Bastillefile via authdns-zone-tool, deploy via
# ansible, sign the zone, and restart NSD (a brand-new zone always needs a
# full restart to be loaded - reload only works for content changes to an
# already-loaded zone, see README.md).
#
# Usage:
#   add-zone.sh <zone> --zonefile <path-to-prepared-zonefile> [options]
#
# The zonefile must already contain the zone's real records (A/AAAA/MX/TXT/
# etc.) - this script only manages SOA/NS/DNSSEC, never invents record data.
#
# Options:
#   --zonefile PATH           Path to the prepared zonefile to onboard. If it
#                              isn't already at files/zones/<zone>.zone, it is
#                              copied there. Required unless that file already
#                              exists (e.g. added by hand in a prior commit).
#   --secondary-provider P     transip (default) | none. "transip" rewrites
#                              SOA+NS to the standard pattern used by every
#                              TransIP-hosted zone onboarded this way so far
#                              (own NS + 3 TransIP NS, TransIP's AXFR source
#                              ranges). "none" skips the SOA/NS rewrite and
#                              secondary_ips entirely - use for anything that
#                              doesn't fit that pattern (e.g. a ClouDNS hidden
#                              master like xs4some.nl) and finish wiring
#                              secondary_ips/NS by hand afterwards.
#   --mname NAME               SOA MNAME, no trailing dot (default: ns.xs4some.nl)
#   --rname NAME                SOA RNAME, no trailing dot (default: hostmaster.<zone>)
#   --unsigned                  Skip DNSSEC key generation/signing entirely.
#                                Strongly discouraged - see README.md's "Sign
#                                before transferring" rule.
#   --check                      Pass --check through to ansible-playbook (dry
#                                run the deploy step; keys are still generated
#                                and the git-tracked files are still edited).
#   --skip-deploy                Skip the ansible-playbook step entirely (e.g.
#                                to review the vars.yaml/vault.yaml diff first,
#                                then deploy by hand).
#
# Requires: go, ssh (with connectivity + auth to the primary host, see
# authdns_primary_host in vars.yaml), ansible-playbook, ansible-vault (vault
# password available per ansible.cfg's vault_password_file), jq.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ANSIBLE_DIR="$REPO_ROOT/jails/host-config/ansible"
VARS_YAML="$ANSIBLE_DIR/group_vars/all/vars.yaml"
VAULT_YAML="$ANSIBLE_DIR/group_vars/all/vault.yaml"
BASTILLEFILE="$REPO_ROOT/jails/authdns/bastille-primary/Bastillefile"
ZONES_DIR="$REPO_ROOT/jails/authdns/files/zones"
TOOL_DIR="$REPO_ROOT/jails/authdns/scripts/authdns-zone-tool"
REMOTE_ZONES_DIR="/usr/local/etc/nsd/zones"

tool() { (cd "$TOOL_DIR" && go run . "$@"); }

usage() { echo "usage: $0 <zone> --zonefile <path> [--secondary-provider transip|none] [--mname M] [--rname R] [--unsigned] [--check] [--skip-deploy]" >&2; exit 1; }

[[ $# -ge 1 ]] || usage
ZONE="$1"; shift

ZONEFILE=""
SECONDARY_PROVIDER="transip"
MNAME="ns.xs4some.nl"
RNAME=""
UNSIGNED=false
CHECK_FLAG=()
SKIP_DEPLOY=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --zonefile) ZONEFILE="$2"; shift 2 ;;
    --secondary-provider) SECONDARY_PROVIDER="$2"; shift 2 ;;
    --mname) MNAME="$2"; shift 2 ;;
    --rname) RNAME="$2"; shift 2 ;;
    --unsigned) UNSIGNED=true; shift ;;
    --check) CHECK_FLAG=(--check); shift ;;
    --skip-deploy) SKIP_DEPLOY=true; shift ;;
    *) echo "unknown option: $1" >&2; usage ;;
  esac
done

[[ -n "$RNAME" ]] || RNAME="hostmaster.$ZONE"
LOCAL_ZONE="$ZONES_DIR/$ZONE.zone"

echo "==> Checking $ZONE isn't already onboarded"
if [[ "$(tool zone-exists "$VARS_YAML" "$ZONE")" == "true" ]]; then
  echo "error: $ZONE already exists in authdns_zones - use update-zone.sh instead" >&2
  exit 1
fi

if [[ -n "$ZONEFILE" ]]; then
  echo "==> Copying $ZONEFILE -> $LOCAL_ZONE"
  cp "$ZONEFILE" "$LOCAL_ZONE"
fi
[[ -f "$LOCAL_ZONE" ]] || { echo "error: $LOCAL_ZONE doesn't exist - pass --zonefile <path>" >&2; exit 1; }

SEC_IPS=""
SEC_IPS6=""
PROVIDER_COMMENT=""
case "$SECONDARY_PROVIDER" in
  transip)
    echo "==> Rewriting SOA + NS records (TransIP pattern)"
    tool upsert-soa-ns "$LOCAL_ZONE" \
      --mname "$MNAME" --rname "$RNAME" \
      --ns ns.xs4some.nl --ns ns0.transip.net --ns ns1.transip.nl --ns ns2.transip.eu
    SEC_IPS="87.253.155.96/27,157.97.168.160/27"
    PROVIDER_COMMENT="TransIP AXFR ranges"
    ;;
  none)
    echo "==> --secondary-provider none: leaving SOA/NS/secondary_ips as-is (wire up by hand)"
    ;;
  *)
    echo "error: unknown --secondary-provider $SECONDARY_PROVIDER (expected transip|none)" >&2
    exit 1
    ;;
esac

PRIMARY_HOST="$(tool get-primary-host "$VARS_YAML")"
echo "==> Primary host is $PRIMARY_HOST"

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

KSK_BASENAME=""
ZSK_BASENAME=""
DS_RECORD=""

if [[ "$UNSIGNED" == false ]]; then
  echo "==> Generating KSK on $PRIMARY_HOST"
  KSK_BASENAME="$(ssh "$PRIMARY_HOST" "sudo bastille cmd authdns sh -c 'cd $REMOTE_ZONES_DIR && ldns-keygen -a ECDSAP256SHA256 -k $ZONE'" | tail -1)"
  echo "==> Generating ZSK on $PRIMARY_HOST"
  ZSK_BASENAME="$(ssh "$PRIMARY_HOST" "sudo bastille cmd authdns sh -c 'cd $REMOTE_ZONES_DIR && ldns-keygen -a ECDSAP256SHA256 $ZONE'" | tail -1)"
  echo "    KSK: $KSK_BASENAME"
  echo "    ZSK: $ZSK_BASENAME"

  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns cat $REMOTE_ZONES_DIR/$KSK_BASENAME.key" > "$TMPDIR/ksk.key"
  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns cat $REMOTE_ZONES_DIR/$ZSK_BASENAME.key" > "$TMPDIR/zsk.key"
  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns cat $REMOTE_ZONES_DIR/$KSK_BASENAME.private" > "$TMPDIR/ksk.private"
  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns cat $REMOTE_ZONES_DIR/$ZSK_BASENAME.private" > "$TMPDIR/zsk.private"
  DS_RECORD="$(ssh "$PRIMARY_HOST" "sudo bastille cmd authdns cat $REMOTE_ZONES_DIR/$KSK_BASENAME.ds" | tail -1)"

  echo "==> Vault-encrypting private key material (full .private file content, see README.md)"
  (cd "$ANSIBLE_DIR" && ansible-vault encrypt_string --stdin-name ksk < "$TMPDIR/ksk.private" > "$TMPDIR/ksk.vault")
  (cd "$ANSIBLE_DIR" && ansible-vault encrypt_string --stdin-name zsk < "$TMPDIR/zsk.private" > "$TMPDIR/zsk.vault")

  echo "==> Adding $ZONE to vars.yaml"
  tool add-zone-vars "$VARS_YAML" "$ZONE" \
    --dnssec \
    --ksk-basename "$KSK_BASENAME" --ksk-key "$(cat "$TMPDIR/ksk.key")" \
    --zsk-basename "$ZSK_BASENAME" --zsk-key "$(cat "$TMPDIR/zsk.key")" \
    --secondary-ips "$SEC_IPS" --secondary-ips6 "$SEC_IPS6" \
    --provider-comment "$PROVIDER_COMMENT"

  echo "==> Adding $ZONE to vault.yaml"
  tool add-zone-vault "$VAULT_YAML" "$ZONE" --ksk-raw-file "$TMPDIR/ksk.vault" --zsk-raw-file "$TMPDIR/zsk.vault"
else
  echo "==> --unsigned: adding $ZONE to vars.yaml without DNSSEC"
  tool add-zone-vars "$VARS_YAML" "$ZONE" --secondary-ips "$SEC_IPS" --secondary-ips6 "$SEC_IPS6" --provider-comment "$PROVIDER_COMMENT"
fi

echo "==> Adding CP line to Bastillefile"
tool add-bastille-cp "$BASTILLEFILE" "$ZONE"

if [[ "$SKIP_DEPLOY" == true ]]; then
  echo "==> --skip-deploy: skipping ansible-playbook (files are edited, not deployed)"
else
  # --limit PRIMARY_HOST: see update-zone.sh for why - asgard isn't a real
  # FreeBSD host yet, so an unrestricted authdns-tagged run fails there
  # ("Missing sudo password") and set -euo pipefail would abort this script
  # before ever reaching the sign/restart steps below.
  echo "==> Deploying via ansible-playbook --tags authdns --limit $PRIMARY_HOST"
  (cd "$ANSIBLE_DIR" && ansible-playbook -i inventory site.yaml --tags authdns --limit "$PRIMARY_HOST" "${CHECK_FLAG[@]}")
fi

if [[ "$UNSIGNED" == false && "$SKIP_DEPLOY" == false ]]; then
  echo "==> Signing $ZONE on $PRIMARY_HOST"
  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns sh -c 'cd $REMOTE_ZONES_DIR && ldns-signzone -p -n -o $ZONE. $ZONE.zone $KSK_BASENAME $ZSK_BASENAME'"

  echo "==> Restarting NSD on $PRIMARY_HOST (required for a brand-new zone)"
  ssh "$PRIMARY_HOST" "sudo bastille cmd authdns service nsd restart"
fi

echo
echo "==> Done. $ZONE is onboarded."
if [[ -n "$DS_RECORD" ]]; then
  echo "    DS record (publish at the registrar only after verifying the zone resolves correctly):"
  echo "      $DS_RECORD"
fi
echo "    Remember: sign + verify live BEFORE flipping the registrar's NS delegation or configuring a secondary provider (see README.md)."
