#!/bin/sh
set -eu

mkdir -p /data/Documents /data/Music /data/.filen-cli-state
cp /etc/filen-sync/syncPairs.json /data/.filen-cli-state/syncPairs.json
export FILEN_KEYRING_SHIM_FILE=/data/.filen-cli-state/keyring-shim.json

if [ "${FILEN_SYNC_ENABLED:-false}" != "true" ]; then
  echo "Filen sync is disabled; sleeping without touching local or remote data."
  while sleep 3600; do :; done
fi

exec filen sync --continuous
