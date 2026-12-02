# Enphase Envoy (IQ Gateway) -> MQTT as a container on the RB5009, for the solar panels in Grafana.
# Status: applied 2026-12-02. See router/README.md "Solar (Envoy)".
#
# Prereqs (once):
#   - the image is published: router/envoy/build.sh push (codeberg.org/readefries/envoy)
#   - /file add name=usb1/envoy type=directory, then in usb1/envoy:
#       envoy.json    from router/envoy/envoy.json (no secrets)
#       token         the owner token from entrez.enphaseenergy.com, one line (repo: ENVOY_TOKEN in
#                     .env.secrets). It lasts a year; the container warns on ntfy 30 days before.
#       ntfy-topic    the ntfy topic from the vault (ntfy_topic), one line (optional; copy the
#                     one the backup container has in usb1/backup/config)
#     These sit on the USB disk, whose SMB/media sharing must stay off.
#   - the Envoy keeps its address: make its DHCP lease static (172.16.0.83, MAC 00:1D:C0:7B:31:B8)
#
# The veth gets its own address (nothing connects *to* the container). It reaches the Envoy on the
# LAN, Mosquitto on 172.16.3.15, and ntfy.sh. Telegraf (metrics jail on the edge) reads the topics
# envoy/state and envoy/inverter/<serial> from Mosquitto.

/interface veth
add name=veth-envoy address=172.16.3.47/22,2a02:a457:f2c0::47/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: envoy"
/interface bridge port
add bridge=bridge interface=veth-envoy pvid=1 comment="container: envoy"
/container mounts
add list=envoy src=usb1/envoy dst=/config comment="envoy: envoy.json, token, ntfy-topic"
/container
add name=envoy remote-image=codeberg.org/readefries/envoy:20261202 interface=veth-envoy \
    root-dir=usb1/containers/envoy mountlists=envoy hostname=envoy dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=48M \
    comment="Enphase Envoy -> MQTT - see router/README.md"
# Wait for status=stopped (/container print), then: /container start envoy
