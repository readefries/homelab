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
    >/dev/null 2>&1 &&
    podman exec "$container" rspamc -h 127.0.0.1:11334 -t 2 stat \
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

# Fetched mail: Soverin's level decides, except for known senders that pass DMARC.
maildir=/var/mail/vhosts/xs4some.nl/readefries/Maildir
wait_for() {
  tries=0
  until podman exec "$container" grep -Rlq "Subject: $1" "$2" 2>/dev/null; do
    tries=$((tries + 1))
    [ "$tries" -lt 15 ] || { echo "Not found in $2: $1" >&2; exit 1; }
    sleep 1
  done
}
# route SUBJECT SENDER-DOMAIN DMARC-RESULT STARS
route() {
  {
    printf 'Received: from mx.soverin.net ([10.0.0.1]) by storage.soverin.net with LMTP; Tue, 22 Dec 2026 10:00:00 +0100\n'
    printf 'Received: from dns.google (dns.google [8.8.4.4]) by mx.soverin.net; Tue, 22 Dec 2026 10:00:00 +0100\n'
    printf 'Authentication-Results: mx.soverin.net; spf=pass smtp.mailfrom=a@%s;\n\tdmarc=%s header.from=%s\n' "$2" "$3" "$2"
    printf 'From: a@%s\nTo: readefries@xs4some.nl\nSubject: %s\n' "$2" "$1"
    printf 'Date: Tue, 22 Dec 2026 10:00:00 +0100\nMessage-ID: <%s@%s>\nX-Soverin-Spam-Level: %s\n\n' "$1" "$2" "$4"
    # The number keeps the text unique: Rspamd won't learn the same message twice.
    printf 'Shall we have lunch together tomorrow, or does the day after suit you better? Bring the drawings of kitchen %s along please.\n' "$(date +%s%N)"
  } | podman exec -i -u vmail "$container" /usr/local/libexec/mail-route "a@$2"
}
route route-ham known.invalid pass '***'
wait_for route-ham "$maildir/new"
podman exec "$container" grep -Rq 'client=8.8.4.4' "$maildir/new"
podman exec -u vmail "$container" /usr/local/libexec/known-senders
route route-known news.known.invalid pass '*********'
route route-forged known.invalid fail '*********'
route route-spam stranger.invalid pass '*****'
wait_for route-known "$maildir/new"
wait_for route-forged "$maildir/.Junk"
wait_for route-spam "$maildir/.Junk"

# Forwarded mail names the other address in To: only Soverin's own Received line has ours.
podman exec -i "$container" python3 - <<'PY'
from importlib.machinery import SourceFileLoader

route = SourceFileLoader("route", "/usr/local/libexec/mail-route").load_module()


def pick(*received, to="someone@outlook.com", delivered="readefries@xs4some.nl"):
    lines = [f"Delivered-To: {delivered}", *(f"Received: {line}" for line in received), f"To: {to}"]
    return route.pick_recipient(route.BytesHeaderParser().parsebytes("\n".join(lines).encode() + b"\n\n"))


STORAGE = "from mx.soverin.net ([10.0.0.1]) by storage.soverin.net with LMTP\n\tfor <readefries@xs4some.nl>; Wed, 30 Dec 2026 18:28:32 +0000"
MX = "from mail.outlook.com (mail.outlook.com [8.8.4.4])\n\t(No client certificate requested)\n\tby mx.soverin.net (Postfix) with ESMTPS id 4jz%s; Wed, 30 Dec 2026 18:28:32 +0000 (UTC)"
FOR = "\n\tfor <%s>"
geertje = MX % (FOR % "geertje@xs4some.nl")
assert pick(STORAGE, geertje) == "geertje@xs4some.nl"
assert pick(STORAGE, geertje, delivered="obe@xs4some.nl") == "obe@xs4some.nl"
# Older lines are the sender's: not used, also when Soverin noted no address.
assert pick(STORAGE, MX % (FOR % "obe@xs4some.nl"), geertje) == "obe@xs4some.nl"
assert pick(STORAGE, MX % "", geertje) == "readefries@xs4some.nl"
assert pick(STORAGE, MX % (FOR % "x@elsewhere.invalid")) == "readefries@xs4some.nl"
assert pick(STORAGE, MX % "", to="hannah@xs4some.nl") == "hannah@xs4some.nl"
PY

# blocked_senders: Junk for that mailbox only, whichever way the mail came in.
for login in geertje readefries; do
  printf 'From: a@news.voordeelpakkers.com\nTo: %s@xs4some.nl\nSubject: blocked-%s\n\nbody\n' "$login" "$login" |
    podman exec -i "$container" sendmail -C /run/mail-config/postfix -i "$login@xs4some.nl"
done
wait_for blocked-geertje /var/mail/vhosts/xs4some.nl/geertje/Maildir/.Junk
wait_for blocked-readefries "$maildir/new"

# A subdomain address reaches its mailbox, not the catch-all's Unknown.
[ "$(podman exec "$container" postmap -c /run/mail-config/postfix -q @de.readefries.nl \
  lmdb:/run/mail-config/postfix/virtual)" = readefries@xs4some.nl ]

# Moving mail over IMAP trains Bayes: into Junk is spam, out of Junk is ham.
podman exec -i "$container" python3 - <<'PY'
import imaplib, ssl, subprocess, time

def learned():
    # From Redis itself: the counters in `rspamc stat` lag behind.
    values = subprocess.run(
        ["redis-cli", "-s", "/run/mail-redis/redis.sock", "HMGET", "RS", "learns_spam", "learns_ham"],
        check=True, capture_output=True, text=True,
    ).stdout.split("\n")
    return {"spam": int(values[0] or 0), "ham": int(values[1] or 0)}

def move(source, target, subject):
    imap.select(source)
    uid = imap.uid("SEARCH", "SUBJECT", subject)[1][0].decode()
    assert uid, f"{subject} not in {source}"
    assert imap.uid("MOVE", uid, target)[0] == "OK"

def expect(kind, count):
    for _ in range(20):
        if learned()[kind] == count:
            return
        time.sleep(1)
    raise SystemExit(f"{kind}: expected {count}, got {learned()}")

imaplib.Commands.setdefault("MOVE", ("SELECTED",))
imap = imaplib.IMAP4_SSL("127.0.0.1", ssl_context=ssl._create_unverified_context())
imap.login("readefries@xs4some.nl", "hardening-test")
before = learned()
move("INBOX", "Junk", "route-ham")
expect("spam", before["spam"] + 1)
move("Junk", "INBOX", "route-ham")
expect("ham", before["ham"] + 1)
after = learned()
move("Junk", "Trash", "route-spam")
time.sleep(3)
assert learned() == after, "moving Junk to Trash must not train"
PY

# The read-only login sees the same mailbox, changes nothing, and is IMAP only.
podman exec -i "$container" python3 - <<'PY'
import imaplib, smtplib, socket, ssl
from base64 import b64encode

READER = ("readefries-mcp@xs4some.nl", "readonly-test")
tls = ssl._create_unverified_context()

def connect(user, password):
    imap = imaplib.IMAP4_SSL("127.0.0.1", ssl_context=tls)
    imap.login(user, password)
    return imap

def state(imap):
    imap.select("INBOX", readonly=True)
    # Without \Recent: the server drops that by itself after the first session.
    return [m.replace(b"\\Recent", b"").split() for m in imap.uid("FETCH", "1:*", "(FLAGS)")[1]]

owner = connect("readefries@xs4some.nl", "hardening-test")
before = state(owner)
assert before[0], "INBOX is empty"

imap = connect(*READER)
# EXAMINE: imaplib itself refuses a SELECT that turns out read-only.
assert imap.select("INBOX", readonly=True)[0] == "OK"
assert imap.uid("SEARCH", "SUBJECT", "route-ham")[1][0], "search found nothing"
assert imap.uid("FETCH", "1:*", "(BODY.PEEK[])")[1][0]
# A read-write SELECT behind imaplib's back: only the ACL stops the writes below.
status, _ = imap._simple_command("SELECT", "INBOX")
assert status == "OK"
imap.uid("STORE", "1:*", "+FLAGS", r"(\Seen \Deleted)")
imap.expunge()
assert imap.uid("COPY", "1:*", "Archive")[0] == "NO"
assert imap.create("Evil")[0] == "NO"
assert imap.append("INBOX", None, None, b"Subject: x\r\n\r\nx\r\n")[0] == "NO"
after = state(owner)
assert after == before, f"the read-only login changed INBOX: {before} -> {after}"

smtp = smtplib.SMTP("127.0.0.1", 587, timeout=15)
smtp.starttls(context=tls)
try:
    smtp.login(*READER)
except smtplib.SMTPAuthenticationError:
    pass
else:
    raise SystemExit("the read-only login can send mail")

def sieve_login(user, password):
    raw = socket.create_connection(("127.0.0.1", 4190), 15)
    def reply(stream):
        while True:
            line = stream.readline()
            if not line or line.startswith((b"OK", b"NO", b"BYE")):
                return line[:2]
    plain = raw.makefile("rb")
    reply(plain)
    raw.sendall(b"STARTTLS\r\n")
    assert reply(plain) == b"OK"
    secure = tls.wrap_socket(raw)
    stream = secure.makefile("rb")
    reply(stream)
    token = b64encode(f"\0{user}\0{password}".encode()).decode()
    secure.sendall(f'AUTHENTICATE "PLAIN" "{token}"\r\n'.encode())
    return reply(stream)

assert sieve_login("readefries@xs4some.nl", "hardening-test") == b"OK"
assert sieve_login(*READER) == b"NO", "the read-only login can edit Sieve rules"
PY

# A stopped filter must not hold up mail: the message passes, marked unscanned.
podman exec -i "$container" python3 - <<'PY'
from importlib.machinery import SourceFileLoader

route = SourceFileLoader("route", "/usr/local/libexec/mail-route").load_module()
route.RSPAMD_URL = "http://127.0.0.1:9/checkv2"
route.time.sleep = lambda _: None
headers = route.BytesHeaderParser().parsebytes(b"Subject: x\n\nbody\n")
result = route.scan(b"Subject: x\n\nbody\n", headers, "", "readefries@xs4some.nl")
assert result == b"X-Spam-Reason: level=0\nX-Rspamd-Score: not scanned\n", result
PY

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
