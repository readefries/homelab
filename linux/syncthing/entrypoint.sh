#!/bin/sh
set -eu

mkdir -p /config /data/Documents /data/Music

if [ ! -f /config/config.xml ]; then
  : "${SYNCTHING_GUI_PASSWORD:?set SYNCTHING_GUI_PASSWORD}"
  syncthing generate \
    --home=/config \
    --gui-user=admin \
    --gui-password="$SYNCTHING_GUI_PASSWORD" >/dev/null
fi

exec syncthing \
  --home=/config \
  --gui-address=0.0.0.0:8384 \
  --no-browser \
  --no-restart
