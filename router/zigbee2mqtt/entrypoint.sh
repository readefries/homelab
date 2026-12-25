#!/bin/sh
# Start the RFC 2217 proxy next to Zigbee2MQTT (see rfc2217-proxy.js), then hand over to
# the stock entrypoint. If the proxy dies, Z2M loses its serial socket, exits, and the
# container restarts.
node /app/rfc2217-proxy.js &

# RouterOS refuses *.json files over SFTP to any user without the `sensitive` policy, and
# the backup jail's `backup` user deliberately doesn't have it (freebsd-final:jails/backup/files/
# router-pull.sh, since replaced by the router's own backup container). Keep plain *.txt
# copies of the two JSON state files beside the originals. No longer needed; remove at
# the next Z2M bump. Restore from a .txt copy: drop the suffix.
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
