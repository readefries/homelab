#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a

: "${SOVERIN_MAIL_PASSWORD:?set SOVERIN_MAIL_PASSWORD in ../.env.secrets}"

export MAIL_SOVERIN_PASSWORD="$SOVERIN_MAIL_PASSWORD"
if [ "$(id -u)" -eq 0 ]; then
  temporary=$(mktemp)
  python3 scripts/bootstrap-getmail-state.py "$temporary" data/mail
else
  temporary=$(sudo -n mktemp)
  sudo -n -E python3 scripts/bootstrap-getmail-state.py "$temporary" data/mail
fi
trap 'sudo -n rm -f "$temporary" 2>/dev/null || rm -f "$temporary"' EXIT INT TERM

uid=$(stat -c %u data/getmail)
gid=$(stat -c %g data/getmail)
name="oldmail-${MAIL_FETCH_HOST:-imap.soverin.net}-${MAIL_FETCH_PORT:-993}-readefries@xs4some.nl-INBOX"
target="data/getmail/$name"

if [ -e "$target" ]; then
  echo "Refusing to replace existing getmail state: $target" >&2
  exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
  install -o "$uid" -g "$gid" -m 0600 "$temporary" "$target"
else
  sudo -n install -o "$uid" -g "$gid" -m 0600 "$temporary" "$target"
fi

echo "Installed getmail state at $target"
