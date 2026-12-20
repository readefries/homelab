#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

failures=0

pass() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*" >&2; failures=$((failures + 1)); }

for command in podman tar gzip findmnt awk sed; do
  if command -v "$command" >/dev/null 2>&1; then
    pass "$command is available"
  else
    fail "$command is missing"
  fi
done

if [ -f ../.env.secrets ]; then
  pass ".env.secrets is present"
else
  fail ".env.secrets is missing"
fi

set -a
# shellcheck source=/dev/null
. ./.env.example
if [ -f .env ]; then
  # shellcheck source=/dev/null
  . ./.env
fi
if [ -f ../.env.secrets ]; then
  # shellcheck source=/dev/null
  . ../.env.secrets
fi
set +a

for variable in \
  FILEN_EMAIL FILEN_PASSWORD FILEN_API_KEY \
  READEFRIES_MAIL_PASSWORD PITER_MAIL_PASSWORD HANNAH_MAIL_PASSWORD \
  OBE_MAIL_PASSWORD GEERTJE_MAIL_PASSWORD \
  CALDAV_READEFRIES_PASSWORD CALDAV_PITER_PASSWORD CALDAV_HANNAH_PASSWORD \
  CALDAV_OBE_PASSWORD CALDAV_GEERTJE_PASSWORD CALDAV_ARTHUR_PASSWORD \
  CALDAV_ELIZABETH_PASSWORD; do
  eval "value=\${$variable:-}"
  if [ -n "$value" ]; then
    pass "$variable is set"
  else
    fail "$variable is not set"
  fi
done

if [ "${MAIL_FETCH_ENABLED:-false}" = "false" ]; then
  pass "live Soverin fetching is disabled"
elif find data/getmail -maxdepth 1 -type f -name 'oldmail-*' -size +0c 2>/dev/null |
  grep -q .; then
  pass "live Soverin fetching has persisted deduplication state"
else
  fail "MAIL_FETCH_ENABLED is set without a non-empty getmail state file"
fi

available_kb=$(df -Pk "$PWD" | awk 'NR == 2 { print $4 }')
if [ "${available_kb:-0}" -ge 10485760 ]; then
  pass "at least 10 GiB is available for staged restores"
else
  fail "less than 10 GiB is available for staged restores"
fi

quadlet=/usr/libexec/podman/quadlet
if [ ! -x "$quadlet" ]; then
  pass "Quadlet generator not installed here; skipping unit validation"
elif "$quadlet" -dryrun -user >/dev/null 2>&1; then
  pass "Quadlet units generate cleanly"
else
  fail "Quadlet units do not generate (run: $quadlet -dryrun -user)"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures preflight check(s) failed." >&2
  exit 1
fi

echo "Linux recovery preflight passed."
