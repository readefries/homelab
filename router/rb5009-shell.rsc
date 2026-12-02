# A shell on the network: sshd + network tools in a container on the RB5009, so there is
# a way into the LAN from the WireGuard clients that doesn't depend on any other host
# (`ssh router` used to go through mnemonic). Status: applied 2026-12-02.
#
# Use it: ssh readefries@172.16.3.46  (from the LAN or over WireGuard), then `ssh admin@172.16.3.254`
# or any other host from there; or as a jump host: ssh -J readefries@172.16.3.46 admin@172.16.3.254
# Key-only login (usb1/shell/config/authorized_keys), no password, no root login.
#
# Prereqs (once):
#   - image published: router/shell/build.sh push (codeberg.org/readefries/router-shell)
#   - the directories, and your public key (the container refuses to start without it):
#       /file add name=usb1/shell type=directory
#       /file add name=usb1/shell/config type=directory
#       /file add name=usb1/shell/home type=directory
#       scp ~/.ssh/id_ed25519.pub admin@172.16.3.254:usb1/shell/config/authorized_keys
#     The host key is generated into usb1/shell/config/ssh on first start and then kept.
#
# Who can reach it: the whole LAN and the WireGuard clients (they are in the LAN list), but
# NOT the edge VPS: it is internet-facing and the wg-edge rules let it into 172.16.3.0/24,
# so the last rule below carves this one address out of that.
#
# The container sits on the LAN with its own address and can reach everything the LAN can,
# including the edge's jails over wg-edge. Treat the key like one that opens the network.

/interface veth
add name=veth-shell address=172.16.3.46/22,2a02:a457:f2c0::46/64 \
    gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1 comment="container: shell"
/interface bridge port
add bridge=bridge interface=veth-shell pvid=1 comment="container: shell"
/container mounts
add list=shell src=usb1/shell/config dst=/config comment="shell: authorized_keys + sshd host key"
add list=shell src=usb1/shell/home dst=/home/readefries comment="shell: the user's home (known_hosts, history)"
/container
add name=shell remote-image=codeberg.org/readefries/router-shell:3.24.4-20261202-2 interface=veth-shell \
    root-dir=usb1/containers/shell mountlists=shell hostname=router-shell dns=9.9.9.9 \
    start-on-boot=yes restart-policy=always logging=yes memory-high=128M \
    comment="ssh shell on the network - see router/README.md"
# Wait for status=stopped (/container print), then: /container start shell

# Keep the internet-facing edge VPS away from it (ssh is key-only, this is defence in depth).
/ip firewall filter
add chain=forward action=drop in-interface=wg-edge dst-address=172.16.3.46 \
    comment="fwd: edge VPS -x-> shell container" \
    place-before=[find comment="fwd: edge VPS -> home jails only"]
