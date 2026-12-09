#!/bin/sh
set -eu

cd "$(dirname "$0")"

compose=${COMPOSE_COMMAND:-$(cd ../scripts && pwd)/compose.sh}
compose_file="$PWD/compose-mail-readonly.yaml"
container=hardening-mail-readonly

cleanup() {
  (
    cd ..
    "$compose" -f "$compose_file" down --remove-orphans >/dev/null 2>&1
  ) || true
}
trap cleanup EXIT INT TERM

(
  cd ..
  "$compose" -f "$compose_file" up -d --build --force-recreate
)

attempt=0
while [ "$attempt" -lt 30 ]; do
  if podman exec "$container" postfix -c /run/mail-config/postfix status \
    >/dev/null 2>&1; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 2
done

if [ "$attempt" -eq 30 ]; then
  podman logs --tail=100 "$container" >&2
  exit 1
fi

readonly=$(podman inspect "$container" --format '{{.HostConfig.ReadonlyRootfs}}')
security=$(podman inspect "$container" --format '{{json .HostConfig.SecurityOpt}}')
caps=$(podman inspect "$container" --format '{{json .EffectiveCaps}}')
[ "$readonly" = true ]
echo "$security" | grep -q no-new-privileges
[ "$(printf '%s' "$caps" | jq 'length')" -eq 8 ]

if podman exec "$container" sh -c 'touch /root-readonly-test' \
  >/dev/null 2>&1; then
  echo "Mail container unexpectedly wrote to its root filesystem" >&2
  exit 1
fi
podman exec "$container" sh -c \
  'touch /run/writable-test /var/spool/postfix/writable-test \
    /var/lib/rspamd/writable-test /var/mail/vhosts/writable-test'

podman exec "$container" \
  doveadm -c /run/mail-config/dovecot/dovecot.conf \
  auth test readefries@xs4some.nl hardening-test >/dev/null
podman exec "$container" sh -c \
  'printf "a LOGIN readefries@xs4some.nl hardening-test\r\na LOGOUT\r\n" |
    openssl s_client -quiet -connect 127.0.0.1:993 \
      -servername mail.xs4some.nl 2>/dev/null' | grep -q 'a OK'
podman exec "$container" python3 -c \
  'import socket; s=socket.create_connection(("127.0.0.1", 4190), 3); s.sendall(b"LOGOUT\r\n"); data=b"".join(iter(s.makefile("rb").readline, b"")); assert b"\"IMPLEMENTATION\"" in data and b"OK" in data'
podman exec "$container" python3 -c \
  'import smtplib, ssl; s=smtplib.SMTP("127.0.0.1", 587, timeout=5); s.ehlo(); s.starttls(context=ssl._create_unverified_context()); s.login("readefries@xs4some.nl", "hardening-test"); s.quit()'
podman exec "$container" python3 -c \
  'import socket; s=socket.create_connection(("127.0.0.1", 11332), 3); s.close()'

podman exec "$container" sh -c \
  'postsuper -c /run/mail-config/postfix -d ALL >/dev/null 2>&1 || true'
subject="readonly-local-delivery-$(date +%s)"
podman exec "$container" sh -c \
  "printf 'From: sender@example.invalid\nTo: readefries@xs4some.nl\nSubject: $subject\n\nbody\n' |
    sendmail -C /run/mail-config/postfix/main.cf -i readefries@xs4some.nl"
attempt=0
while [ "$attempt" -lt 10 ]; do
  if podman exec "$container" grep -Rq "$subject" \
    /var/mail/vhosts/xs4some.nl/readefries/Maildir 2>/dev/null; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 2
done
[ "$attempt" -lt 10 ]

podman exec "$container" sh -c \
  'printf "From: sender@example.invalid\nTo: queue-target@outside.invalid\nSubject: queue-survival\n\nbody\n" |
    sendmail -C /run/mail-config/postfix/main.cf -i queue-target@outside.invalid'
sleep 5
queue_before=$(podman exec "$container" \
  postqueue -c /run/mail-config/postfix -p |
  awk '/^[A-F0-9]+[[:space:]]/ {print $1}')
[ -n "$queue_before" ]

podman restart "$container" >/dev/null
sleep 12
podman exec "$container" \
  postfix -c /run/mail-config/postfix status >/dev/null
queue_after=$(podman exec "$container" \
  postqueue -c /run/mail-config/postfix -p |
  awk '/^[A-F0-9]+[[:space:]]/ {print $1}')
[ "$queue_before" = "$queue_after" ]

echo "Read-only mail test passed."
echo "Queue ID $queue_after survived a container restart."
echo "Root writes were blocked; config, queue, cache and mail data mounts worked."
