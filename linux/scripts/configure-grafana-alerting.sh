#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

if [ ! -f ../.env.secrets ]; then
  echo "No ../.env.secrets found; skipping Grafana alert provisioning." >&2
  exit 0
fi

set -a
# shellcheck source=/dev/null
. ../.env.secrets
set +a

: "${NTFY_TOPIC:?set NTFY_TOPIC in ../.env.secrets}"

mkdir -p data/grafana-provisioning
sed \
  -e "s|{{ ntfy_topic }}|$NTFY_TOPIC|g" \
  -e 's/{% raw %}//g' \
  -e 's/{% endraw %}//g' \
  ../jails/host-config/ansible/roles/metrics/templates/grafana-alerting.yaml.j2 \
  >data/grafana-provisioning/homelab-alerting.yaml
chmod 0640 data/grafana-provisioning/homelab-alerting.yaml
