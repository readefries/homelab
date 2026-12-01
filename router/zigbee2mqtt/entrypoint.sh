#!/bin/sh
# Start the RFC 2217 proxy next to Zigbee2MQTT (see rfc2217-proxy.js), then hand over to
# the stock entrypoint. If the proxy dies, Z2M loses its serial socket, exits, and the
# container restarts.
node /app/rfc2217-proxy.js &

# RouterOS refuses *.json files over SFTP to any user without the `sensitive` policy, and
# the backup jail's `backup` user deliberately doesn't have it (jails/backup/files/
# router-pull.sh). Keep plain *.txt copies of the two JSON state files beside the
# originals so they can be backed up. Restore: drop the .txt suffix.
(
  d=${ZIGBEE2MQTT_DATA:-/app/data}
  while true; do
    for f in coordinator_backup state; do
      [ -f "$d/$f.json" ] && cp "$d/$f.json" "$d/$f.json.txt.tmp" && mv "$d/$f.json.txt.tmp" "$d/$f.json.txt"
    done
    sleep 300
  done
) &

exec docker-entrypoint.sh "$@"
