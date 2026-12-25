# Nest heating schedules as a container on the RB5009. Copy to homelab
# (private) and apply there; see codeberg.org/readefries/nest-schedules.
#
# Prereqs (once):
#   - the image is published: container/build.sh push
#   - /file add name=usb1/nest-schedules type=directory
#     scp schedules.example.json router:usb1/nest-schedules/config.json   # then edit
#     scp tokens.json router:usb1/nest-schedules/tokens.json               # mode 600
#     (tokens.json comes from tools/nest_auth.py in sfos-control-nest)
#   - TLS is terminated by Caddy on the router (see Caddyfile.nest-schedules),
#     which proxies to the container's plain HTTP; the container itself stays
#     reachable only from the router/Caddy and WireGuard:
#       /ip firewall filter
#       add chain=input action=drop src-address=172.16.3.45 protocol=tcp dst-port=8080 \
#         comment="nest-schedules: only Caddy/WG may reach the API"
#       (with allow rules for the Caddy container and the WireGuard interfaces,
#        and a drop for the guest VLAN; WAN is dropped by the default rules)
#
# The veth gets its own address so the REST API is reachable from LAN/WireGuard;
# the container needs WAN for googleapis.com, so the forward chain must NAT it.

/interface veth
add name=veth-nest-schedules address=172.16.3.45/22,fd6d:b845:4ec3::45/64 \
    gateway=172.16.3.254 gateway6=fd6d:b845:4ec3::1 comment="container: nest-schedules"
/interface bridge port
add bridge=bridge interface=veth-nest-schedules pvid=1 comment="container: nest-schedules"
/container mounts
add list=nest-schedules src=usb1/nest-schedules dst=/config comment="nest-schedules config, tokens, state"
/container
add name=nest-schedules remote-image=codeberg.org/readefries/nest-schedules:latest interface=veth-nest-schedules \
    root-dir=usb1/containers/nest-schedules mountlists=nest-schedules hostname=nest-schedules dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=64M \
    comment="Nest heating schedules - see codeberg.org/readefries/nest-schedules"
# Wait for status=stopped (/container print), then: /container start nest-schedules
#
# Image updates: container/build.sh push, then container/update.sh <new-tag>.
