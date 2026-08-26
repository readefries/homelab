#!/bin/sh
# Re-signs any DNSSEC-signed zone on this host's authdns jail whose RRSIGs are
# within THRESHOLD_DAYS of expiring, using its existing KSK/ZSK (never
# generates new keys -- see authdns/README.md's DNSSEC section for why that's
# a hard rule for a live zone), bumps its SOA serial by one, and reloads NSD
# once at the end if anything changed.
#
# Runs from cron on authdns_primary_host ONLY (see the authdns role) -- DNSSEC
# private key material and the hand-edited zonefiles only live on the primary;
# the secondary just AXFRs whatever the primary re-signs, nothing to do there.
# Same "cron is the real mechanism, Ansible only ever runs from a laptop" logic
# as check-nsd-update.sh in this same directory -- this script has to keep
# working indefinitely without Ansible ever running again.
#
# Deliberately discovers zones by scanning the jail's own zones directory
# rather than being handed a zone list, so it keeps covering every
# DNSSEC-signed zone even if vars.yaml drifts from what's actually live, or a
# zone gets onboarded by hand.
#
# Usage: resign-expiring-zones.sh

set -u

JAIL=authdns
JAILROOT="/usr/local/bastille/jails/${JAIL}/root"
ZONESDIR="${JAILROOT}/usr/local/etc/nsd/zones"
THRESHOLD_DAYS=14
NTFY=/usr/local/sbin/ntfy-alert.sh
now=$(date +%s)
threshold=$((THRESHOLD_DAYS * 86400))
need_reload=false
failed=false

[ -d "$ZONESDIR" ] || { echo "no ${ZONESDIR} on this host, nothing to do"; exit 0; }

for signed in "${ZONESDIR}"/*.zone.signed; do
	[ -e "$signed" ] || continue
	zone=$(basename "$signed" .zone.signed)
	zonefile="${ZONESDIR}/${zone}.zone"

	# ldns-signzone stamps every RRset with the same inception/expiration in one
	# run, so any single RRSIG's expiration is representative -- take the
	# soonest one anyway, in case a future partial hand re-sign ever makes that
	# not true.
	soonest=$(awk '$0 !~ /^;/ && $4=="RRSIG"{print $9}' "$signed" | sort -n | head -1)
	if [ -z "$soonest" ]; then
		echo "${zone}: no RRSIG found in ${signed}, skipping"
		continue
	fi
	expiry_epoch=$(TZ=UTC date -j -f "%Y%m%d%H%M%S" "$soonest" "+%s" 2>/dev/null)
	if [ -z "$expiry_epoch" ]; then
		echo "${zone}: could not parse RRSIG expiration '${soonest}', skipping"
		continue
	fi

	remaining=$((expiry_epoch - now))
	if [ "$remaining" -ge "$threshold" ]; then
		continue
	fi

	echo "${zone}: RRSIG expires in $((remaining / 86400))d, re-signing"

	kskbase=""
	zskbase=""
	for keyfile in "${ZONESDIR}"/K"${zone}".+013+*.private; do
		[ -e "$keyfile" ] || continue
		base=$(basename "$keyfile" .private)
		if [ -z "$kskbase" ]; then kskbase="$base"; else zskbase="$base"; fi
	done
	if [ -z "$kskbase" ] || [ -z "$zskbase" ]; then
		echo "${zone}: could not find both KSK+ZSK key files, skipping"
		[ -x "$NTFY" ] && "$NTFY" high "DNSSEC re-sign failed on $(hostname)" "${zone}: missing KSK/ZSK key files under ${ZONESDIR}"
		failed=true
		continue
	fi

	# Bump the SOA serial by one rather than trying to preserve the human
	# YYYYMMDDnn convention used for hand-edits -- just as valid per RFC 1982
	# serial arithmetic, and avoids collisions if a human bumps the same zone
	# the same day this also fires.
	oldserial=$(awk '$0 !~ /^;/ {for (i=1;i<=NF;i++) if ($i=="SOA") {print $(i+3); exit}}' "$zonefile")
	if [ -z "$oldserial" ]; then
		echo "${zone}: could not find SOA serial in ${zonefile}, skipping"
		[ -x "$NTFY" ] && "$NTFY" high "DNSSEC re-sign failed on $(hostname)" "${zone}: could not find SOA serial in ${zonefile}"
		failed=true
		continue
	fi
	newserial=$((oldserial + 1))
	sed -i '' "/SOA/s/${oldserial}/${newserial}/" "$zonefile"

	if bastille cmd "$JAIL" sh -c "cd /usr/local/etc/nsd/zones && ldns-signzone -p -n -o ${zone}. ${zone}.zone ${kskbase} ${zskbase}"; then
		echo "${zone}: re-signed (serial ${oldserial} -> ${newserial})"
		need_reload=true
	else
		echo "${zone}: ldns-signzone FAILED"
		[ -x "$NTFY" ] && "$NTFY" high "DNSSEC re-sign failed on $(hostname)" "${zone}: ldns-signzone failed after bumping serial to ${newserial} -- zone may now be unsigned/stale, check manually"
		failed=true
	fi
done

if [ "$need_reload" = true ]; then
	if bastille cmd "$JAIL" service nsd reload; then
		echo "nsd reloaded"
	else
		echo "service nsd reload FAILED after re-signing"
		[ -x "$NTFY" ] && "$NTFY" high "NSD reload failed on $(hostname)" "Re-signed one or more zones but 'service nsd reload' failed -- check nsd.log"
		failed=true
	fi
fi

[ "$failed" = true ] && exit 1
exit 0
