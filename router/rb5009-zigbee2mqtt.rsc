# Zigbee2MQTT as a container on the RB5009.
# Status: applied 2026-12-01. See router/README.md.
#
# Prereqs (once):
#   - the ConBee II is on the USB hub and published by /port remote-access on 7002
#     (115200 8N1, LAN only; see README), and `rfc2217-proxy.js` answers a version request
#   - the image is published: router/zigbee2mqtt/build.sh push
#   - /file add name=usb1/zigbee2mqtt type=directory, then copy configuration.yaml from
#     this repo plus database.db, devices.yaml, groups.yaml, state.json from the backup
#     (Filen, /backups/zigbee2mqtt)
#   - no other Z2M runs: two can't share one coordinator
#
# The address is fixed: Caddy proxies zigbee.xs4some.nl to it.

/interface veth
add name=veth-z2m address=172.16.3.16/22,fd6d:b845:4ec3::16/64 \
    gateway=172.16.3.254 gateway6=fd6d:b845:4ec3::1 comment="container: zigbee2mqtt"
/interface bridge port
add bridge=bridge interface=veth-z2m pvid=1 comment="container: zigbee2mqtt"
/container mounts
add list=z2m src=usb1/zigbee2mqtt dst=/app/data comment="zigbee2mqtt config + state (database.db)"
/container
add name=zigbee2mqtt remote-image=codeberg.org/readefries/zigbee2mqtt:2.14.4-20261225 interface=veth-z2m \
    root-dir=usb1/containers/zigbee2mqtt mountlists=z2m hostname=zigbee2mqtt dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=300M \
    comment="Zigbee2MQTT + ConBee RFC 2217 proxy - see router/README.md"
# Wait for status=stopped (/container print), then: /container start zigbee2mqtt
