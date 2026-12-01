# P1 meter -> MQTT as a container on the RB5009 (replaces the p1meter jail).
# Status: staged, not applied. See router/README.md "P1 meter container".
#
# Prereqs (once):
#   - the P1 cable is on the USB hub: /port print shows it, and
#     /port remote-access exposes it on TCP 7001 (see README), LAN only
#   - the image is published: router/p1meter/build.sh push (codeberg.org/readefries/p1meter)
#   - /file add name=usb1/p1meter type=directory
#     scp router/p1meter/p1meter.json router:usb1/p1meter/p1meter.json
#   - STOP the jail first (`bastille stop p1meter` on mnemonic): two publishers on
#     p1meter/state would interleave, and both set the retained availability topic.
#
# The veth gets its own address (nothing connects *to* p1meter, so it doesn't need to
# take over the jail's .24).

/interface veth
add name=veth-p1meter address=172.16.3.42/22,2a02:a457:f2c0::42/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: p1meter"
/interface bridge port
add bridge=bridge interface=veth-p1meter pvid=1 comment="container: p1meter"
/container mounts
add list=p1meter src=usb1/p1meter dst=/config comment="p1meter config (no secrets: Mosquitto is anonymous)"
/container
add name=p1meter remote-image=codeberg.org/readefries/p1meter:20261201 interface=veth-p1meter \
    root-dir=usb1/containers/p1meter mountlists=p1meter hostname=p1meter dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=48M \
    comment="P1 meter -> MQTT - see router/README.md"
# Wait for status=stopped (/container print), then: /container start p1meter
