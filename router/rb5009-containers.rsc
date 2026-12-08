# Containers on the RB5009: AdGuard Home (DNS) and Mosquitto (MQTT), taking over from
# the dns and mqtt jails on mnemonic. Full runbook (device-mode, disk, upload, test,
# cutover, rollback): router/README.md, "Containers".
#
# This script is the STAGING deploy: both containers come up on spare addresses
# (172.16.3.40 / .41 and their ::40 / ::41 twins) next to the still-running jails, so
# they can be tested without touching a single client. The cutover to .7 / .15 is a
# separate script (rb5009-containers-cutover.rsc), run only after the tests pass.
#
# Preconditions (see the runbook; this script does NOT do these):
#   - the container package is installed (done 2026-11-12) AND device-mode allows it:
#       /system device-mode update container=yes   + press the button / cold boot
#   - the 2.5" WD disk is formatted ext4 and shows as usb1 in /disk print
#   - the two config files are uploaded:
#       scp router/adguard/AdGuardHome.yaml router:usb1/adguard/conf/AdGuardHome.yaml
#       scp router/mosquitto/mosquitto.conf  router:usb1/mosquitto/config/mosquitto.conf
#
# Run once:  /import file=rb5009-containers.rsc verbose=yes
# `add` lines aren't idempotent; to re-run, remove the containers, mounts, veths and
# bridge ports with these comments first.
#
# Addressing: each container gets a veth that is a plain port of the LAN bridge
# (pvid 1, untagged — the bridge has vlan-filtering on), so a container is just
# another host on 172.16.0.0/22 with its own MAC. No NAT, no extra firewall rules:
# LAN clients reach it at L2, WireGuard clients via the existing "fwd: WireGuard ->
# LAN" rule, and its own traffic to the internet leaves like any LAN host's.

# --- Where container data lives: everything on the USB disk, nothing on flash. -----
/container config
set registry-url=https://registry-1.docker.io tmpdir=usb1/containers/tmp layer-dir=usb1/containers/layers

/file
add name=usb1/containers type=directory
add name=usb1/containers/tmp type=directory
add name=usb1/containers/layers type=directory

# --- Network ---------------------------------------------------------------------
/interface veth
add name=veth-adguard address=172.16.3.40/22,2a02:a457:f2c0::40/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: adguard (staging .40, cutover -> .7)"
add name=veth-mosquitto address=172.16.3.41/22,2a02:a457:f2c0::41/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: mosquitto (staging .41, cutover -> .15)"

/interface bridge port
add bridge=bridge interface=veth-adguard pvid=1 comment="container: adguard"
add bridge=bridge interface=veth-mosquitto pvid=1 comment="container: mosquitto"

# --- Mounts ------------------------------------------------------------------------
/container mounts
add list=adguard src=usb1/adguard/conf dst=/opt/adguardhome/conf comment="adguard config (AdGuardHome.yaml)"
add list=adguard src=usb1/adguard/work dst=/opt/adguardhome/work comment="adguard data: filters, querylog, stats"
add list=mosquitto src=usb1/mosquitto/config dst=/mosquitto/config comment="mosquitto config"
add list=mosquitto src=usb1/mosquitto/data dst=/mosquitto/data comment="mosquitto persistence"

# --- Containers ----------------------------------------------------------------------
# Images were pinned to the versions the jails ran (AdGuard 0.107.79, Mosquitto 2.1.2),
# so the config schema/behaviour was identical on day one; AdGuard is on v1.0.2 since
# 2026-12-07 and Mosquitto on 2.1.4 since 2026-11-27. Bump deliberately: a daily
# check on mnemonic alerts on new releases; the steps are in router/README.md,
# "Updating the images". The tags are also in router_container_images in group_vars.
#
# memory-high is a soft cap (reclaim pressure, not OOM-kill): the jails used ~85 MB
# (AdGuard) and a few MB (Mosquitto); the router has ~860 MB free. Routing must win.
#
# dns= is the container's own /etc/resolv.conf — only used for pulling filter lists
# before AdGuard's own resolver is up, so point it at Quad9, never at AdGuard itself.
/container
add name=adguard remote-image=adguard/adguardhome:v1.0.2 interface=veth-adguard \
    root-dir=usb1/containers/adguard mountlists=adguard hostname=adguard dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=256M \
    comment="AdGuard Home - see router/README.md Containers"
add name=mosquitto remote-image=eclipse-mosquitto:2.1.4-alpine interface=veth-mosquitto \
    root-dir=usb1/containers/mosquitto mountlists=mosquitto hostname=mosquitto dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=64M \
    comment="Mosquitto - see router/README.md Containers"

# The pull runs in the background; start each container once its status is "stopped"
# (i.e. extracted): /container print   then   /container start adguard,mosquitto
