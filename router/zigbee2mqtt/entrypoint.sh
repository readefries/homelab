#!/bin/sh
# Start the RFC 2217 proxy next to Zigbee2MQTT (see rfc2217-proxy.js), then hand over to
# the stock entrypoint. If the proxy dies, Z2M loses its serial socket, exits, and the
# container restarts.
node /app/rfc2217-proxy.js &
exec docker-entrypoint.sh "$@"
