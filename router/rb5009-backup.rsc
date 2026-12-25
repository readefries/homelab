# Nightly Filen backup of the router containers' state, run by a container on the RB5009
# (replaces the backup jail's router-pull.sh chain). Status: applied 2026-12-01.
#
# What it backs up: usb1/zigbee2mqtt, usb1/adguard/conf, usb1/mosquitto/data (the three
# directories that hold state), mounted read-only. Jobs: router/backup/jobs.conf. See
# router/README.md "Backups of the container state".
#
# Prereqs (once):
#   - image published: router/backup/build.sh push (codeberg.org/readefries/router-backup)
#   - /file add name=usb1/backup type=directory (and usb1/backup/config, usb1/backup/status)
#   - usb1/backup/config/ needs three files:
#       jobs.conf    from router/backup/jobs.conf
#       rclone.conf  the `filen` remote, with the already-obscured credentials the backup
#                    jail uses: /usr/local/bastille/jails/backup/root/root/.config/rclone/rclone.conf
#                    (the same Filen account; created by the `backup` Ansible role from the vault)
#       ntfy-topic   the topic from the vault (ntfy_topic), one line, for failure alerts
#     Both secrets sit on the USB disk, whose SMB/media sharing must stay off
#     (/disk print detail where slot=usb1).
#
# The veth gets its own address (nothing connects *to* the backup container).

/interface veth
add name=veth-backup address=172.16.3.48/22,2a02:a457:f2c0::48/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: backup"
/interface bridge port
add bridge=bridge interface=veth-backup pvid=1 comment="container: backup"
/container mounts
add list=backup src=usb1/zigbee2mqtt dst=/data/zigbee2mqtt mode=ro comment="backup source: zigbee2mqtt state"
add list=backup src=usb1/adguard/conf dst=/data/adguard mode=ro comment="backup source: AdGuard config"
add list=backup src=usb1/mosquitto/data dst=/data/mosquitto mode=ro comment="backup source: mosquitto persistence"
add list=backup src=usb1/backup/config dst=/config comment="backup: jobs.conf, rclone.conf, ntfy-topic"
add list=backup src=usb1/backup/status dst=/status comment="backup: per-job heartbeat files"
/container
add name=backup remote-image=codeberg.org/readefries/router-backup:1.76.0-20261201 interface=veth-backup \
    root-dir=usb1/containers/backup mountlists=backup hostname=backup dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=96M \
    comment="Nightly Filen backup of the container state - see router/README.md"
# Wait for status=stopped (/container print), then: /container start backup
# (it runs one backup right away when /status is empty, then nightly at 01:00 UTC).
