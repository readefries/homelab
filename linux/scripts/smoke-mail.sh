#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

set -a
if [ -f .env ]; then
  # shellcheck source=/dev/null
  . ./.env
fi
if [ -f ../.env.secrets ]; then
  # shellcheck source=/dev/null
  . ../.env.secrets
fi
set +a

: "${READEFRIES_MAIL_PASSWORD:?set READEFRIES_MAIL_PASSWORD or provide .env.secrets}"

SMOKE_HOST=${SMOKE_HOST:-}
if [ -z "$SMOKE_HOST" ]; then
  if [ -n "${CONTAINER_HOST:-}" ] || [ -n "${DOCKER_HOST:-}" ]; then
    SMOKE_HOST=host.containers.internal
  else
    SMOKE_HOST=127.0.0.1
  fi
fi

export SMOKE_HOST
export MAIL_IMAPS_PORT="${MAIL_IMAPS_PORT:-1993}"
export MAIL_SUBMISSION_PORT="${MAIL_SUBMISSION_PORT:-1587}"
export MAIL_MANAGESIEVE_PORT="${MAIL_MANAGESIEVE_PORT:-14190}"
export MAIL_LOGIN="${MAIL_LOGIN:-readefries@xs4some.nl}"
export MAIL_PASSWORD="$READEFRIES_MAIL_PASSWORD"

python3 - <<'PY'
import imaplib
import os
import smtplib
import ssl

host = os.environ["SMOKE_HOST"]
login = os.environ["MAIL_LOGIN"]
password = os.environ["MAIL_PASSWORD"]
context = ssl._create_unverified_context()

with imaplib.IMAP4_SSL(host, int(os.environ["MAIL_IMAPS_PORT"]), ssl_context=context) as imap:
    imap.login(login, password)
    status, _ = imap.select("INBOX")
    if status != "OK":
        raise SystemExit(f"IMAP INBOX select failed: {status}")

with smtplib.SMTP(host, int(os.environ["MAIL_SUBMISSION_PORT"]), timeout=15) as smtp:
    smtp.ehlo()
    smtp.starttls(context=context)
    smtp.ehlo()
    smtp.login(login, password)
PY

printf "CAPABILITY\r\nLOGOUT\r\n" |
  timeout 15 openssl s_client \
    -quiet \
    -connect "${SMOKE_HOST}:${MAIL_MANAGESIEVE_PORT}" \
    -starttls sieve \
    >/dev/null 2>&1

echo "Mail TLS, IMAP login, submission login and ManageSieve tests passed."
