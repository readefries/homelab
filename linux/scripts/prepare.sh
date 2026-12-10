#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ ! -f .env ]; then
  cp .env.example .env
  echo "Created .env; review its placeholder secrets before starting the lab."
fi

mkdir -p \
  data/vaultwarden \
  data/radicale \
  data/pocket-id \
  data/pocket-id-key \
  data/redis \
  data/mail \
  data/getmail \
  data/mail-tls \
  data/mail-runtime/postfix-spool \
  data/mail-runtime/rspamd \
  data/vdirsyncer/status \
  data/unifi-config \
  data/unifi-data \
  data/unifi-logs \
  data/unifi-run \
  data/unifi-mongo \
  data/grafana \
  data/victoria-metrics/snapshots \
  data/syncthing-config \
  data/syncthing/Documents \
  data/syncthing/Music \
  data/grafana-provisioning \
  backups \
  restore

./scripts/configure-radicale-users.sh
./scripts/configure-pocket-id-key.sh
./scripts/configure-grafana-alerting.sh
