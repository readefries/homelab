#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

set -a
# shellcheck source=/dev/null
. ./.env.example
if [ -f .env ]; then
  # shellcheck source=/dev/null
  . ./.env
fi

if [ ! -f ../.env.secrets ]; then
  echo "No ../.env.secrets found; keeping the local Radicale demo user." >&2
  exit 0
fi

# shellcheck source=/dev/null
. ../.env.secrets
set +a

mkdir -p data/radicale-users
temporary=$(mktemp data/radicale-users/users.XXXXXX)
trap 'rm -f "$temporary"' EXIT INT TERM

podman run --rm \
  --env CALDAV_READEFRIES_PASSWORD \
  --env CALDAV_PITER_PASSWORD \
  --env CALDAV_HANNAH_PASSWORD \
  --env CALDAV_OBE_PASSWORD \
  --env CALDAV_GEERTJE_PASSWORD \
  --env CALDAV_ARTHUR_PASSWORD \
  --env CALDAV_ELIZABETH_PASSWORD \
  "$RADICALE_IMAGE" \
  /venv/bin/python -c '
import bcrypt
import os

users = [
    ("readefries", "CALDAV_READEFRIES_PASSWORD"),
    ("piter", "CALDAV_PITER_PASSWORD"),
    ("hannah", "CALDAV_HANNAH_PASSWORD"),
    ("obe", "CALDAV_OBE_PASSWORD"),
    ("geertje", "CALDAV_GEERTJE_PASSWORD"),
    ("arthur", "CALDAV_ARTHUR_PASSWORD"),
    ("elizabeth", "CALDAV_ELIZABETH_PASSWORD"),
]
for username, variable in users:
    password = os.environ.get(variable, "")
    if not password:
        raise SystemExit(f"{variable} is not set")
    digest = bcrypt.hashpw(password.encode(), bcrypt.gensalt(rounds=12)).decode()
    print(f"{username}:{digest}")
' >"$temporary"

chmod 0644 "$temporary"
mv "$temporary" data/radicale-users/users
trap - EXIT INT TERM
