# Home automations (hallway motion light, outside light at sunset) as a container on the
# RB5009 (replaces the automations jail). Status: applied 2026-12-01.
#
# Prereqs (once):
#   - the image is published: router/automations/build.sh push
#   - /file add name=usb1/automations type=directory
#     scp router/automations/automations.json router:usb1/automations/automations.json
#   - STOP the jail first (`bastille stop automations`): both use MQTT client id
#     "automations", so two instances kick each other off the broker, and both would
#     switch the lights.
#
# The veth gets its own address (nothing connects *to* automations). Stateless, so it
# isn't in the backup jobs; the config lives in this repo.

/interface veth
add name=veth-automations address=172.16.3.44/22,2a02:a457:f2c0::44/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: automations"
/interface bridge port
add bridge=bridge interface=veth-automations pvid=1 comment="container: automations"
/container mounts
add list=automations src=usb1/automations dst=/config comment="automations config (no secrets)"
/container
add name=automations remote-image=codeberg.org/readefries/automations:20261224 interface=veth-automations \
    root-dir=usb1/containers/automations mountlists=automations hostname=automations dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=48M \
    comment="Home automations (hallway + outside light) - see router/README.md"
# Wait for status=stopped (/container print), then: /container start automations
#
# Image updates: build.sh push, bump the tag below, then automations/update.sh
# (the router can't change a container's image in place: it stops, removes and
# re-adds the container; the veth/mounts above are unaffected).
