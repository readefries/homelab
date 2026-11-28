#!/bin/sh
# Copies Caddy's certificate for the mail hostname (the edge ingress jail's certificate
# store, nullfs-mounted read-only at /mnt/caddy-certs) to where Dovecot and Postfix
# read it, and reloads both when it changed. Caddy renews it; this runs daily from cron
# and once at deploy. The newest .crt wins, whichever CA (Let's Encrypt or ZeroSSL)
# issued it.
# Usage: mail-cert-sync.sh <hostname>
set -eu
host=${1:?usage: $0 <hostname>}
src=/mnt/caddy-certs
dst=/usr/local/etc/ssl/mail
crt=$(ls -t "$src"/*/"$host"/"$host".crt 2>/dev/null | head -1)
[ -n "$crt" ] || { echo "no certificate for $host under $src yet" >&2; exit 1; }
key="${crt%.crt}.key"
mkdir -p "$dst"; chmod 0755 "$dst"
if cmp -s "$crt" "$dst/fullchain.pem" && cmp -s "$key" "$dst/key.pem"; then
	exit 0
fi
install -m 0644 "$crt" "$dst/fullchain.pem"
install -m 0600 "$key" "$dst/key.pem"
logger -t mail-cert-sync "installed new certificate for $host ($crt)"
service dovecot status >/dev/null 2>&1 && service dovecot reload >/dev/null || true
service postfix status >/dev/null 2>&1 && service postfix reload >/dev/null || true
