#!/bin/sh
set -eu

source_root=/mnt/caddy-data/caddy/certificates
destination=/etc/mail-recovery/tls
config_root=${MAIL_CONFIG_ROOT:-/etc}

while :; do
  certificate=$(
    find "$source_root" -type f -name 'mail.xs4some.nl.crt' \
      -printf '%T@ %p\n' 2>/dev/null |
      sort -nr |
      sed -n '1s/^[^ ]* //p'
  )

  if [ -n "$certificate" ]; then
    key="${certificate%.crt}.key"
    if [ -f "$key" ] &&
      ! cmp -s "$certificate" "$destination/fullchain.pem"; then
      install -m 0644 "$certificate" "$destination/fullchain.pem"
      install -m 0600 "$key" "$destination/key.pem"
      dovecot -c "$config_root/dovecot/dovecot.conf" reload >/dev/null 2>&1 || true
      postfix -c "$config_root/postfix" reload >/dev/null 2>&1 || true
    fi
  fi

  sleep 300
done
