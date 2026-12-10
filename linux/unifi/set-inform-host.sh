#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

host=${1:-${UNIFI_INFORM_ADDRESS:-172.16.31.1}}
case "$host" in
  *[!0-9.]*|'') echo "Invalid IPv4 inform host: $host" >&2; exit 64 ;;
esac

podman exec unifi-db sh -ec '
  mongosh --quiet \
    -u "$MONGO_USER" \
    -p "$MONGO_PASS" \
    --authenticationDatabase "$MONGO_AUTHSOURCE" \
    "$MONGO_DBNAME" \
    --eval "const result = db.setting.updateOne(
      {key: \"super_mgmt\"},
      {\$set: {
        override_inform_host: true,
        override_inform_host_location: \"$1\"
      }}
    ); if (result.matchedCount !== 1) { quit(1); }"
' sh "$host"

echo "UniFi Inform Host set to $host."
