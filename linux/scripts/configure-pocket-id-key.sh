#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ ! -f ../.env.secrets ]; then
  echo "No ../.env.secrets found; skipping Pocket-ID key-file setup." >&2
  exit 0
fi

set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a

: "${POCKET_ID_ENCRYPTION_KEY:?set POCKET_ID_ENCRYPTION_KEY in ../.env.secrets}"

mkdir -p data/pocket-id-key
if [ -d data/pocket-id-key/encryption.key ]; then
  rmdir data/pocket-id-key/encryption.key
fi
umask 077
printf '%s\n' "$POCKET_ID_ENCRYPTION_KEY" >data/pocket-id-key/encryption.key
chmod 0644 data/pocket-id-key/encryption.key
