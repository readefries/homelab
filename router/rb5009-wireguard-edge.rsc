# RB5009 wg-edge: site-to-site WireGuard to the edge VPS (edge.xs4some.nl, OVH), which
# takes over services from mnemonic (jails/TODO.md, "retire mnemonic").
#
#   /import file=rb5009-wireguard-edge.rsc verbose=yes
#
# Run-once like the other scripts (`add` lines aren't idempotent).
#
# Design:
# - Its OWN interface, not a peer on wg-home. wg-home is in the LAN interface list, so
#   its peers get everything a device on the home WiFi gets. The edge is a server on the
#   internet; if it is ever compromised it must not have the LAN.
# - wg-edge is in NO interface list. So by the existing rules: the router itself is
#   unreachable from it except ICMP ("in: all ICMP", then "in: drop everything else"),
#   and nothing is forwarded except what the two rules below allow.
# - The edge dials out (PersistentKeepalive) from its fixed IPv4 159.173.148.90 to UDP
#   51821; the input rule only accepts that source. The router has no endpoint for it.
# - Tunnel 172.16.31.0/24: router .254, edge .1. The edge's jails are 10.20.0.0/24 on
#   the edge (NATed there for the internet); the route below makes them reachable from
#   home. IPv4 only for now.
# - Allowed: edge -> home jails (172.16.3.0/24, e.g. ingress on the edge proxying to a
#   backend that hasn't moved yet), and LAN/wg-home -> edge (host and jails).
# - Keys: the router's private key is generated here (private-key=auto); the edge's
#   lives only on the edge. Only public keys are in this repo. The edge needs the
#   router's public key afterwards (see the last section).

# ---------------------------------------------------------------- interface
/interface wireguard add name=wg-edge listen-port=51821 mtu=1420 comment="site-to-site to the edge VPS (see router/rb5009-wireguard-edge.rsc)"
/ip address add address=172.16.31.254/24 interface=wg-edge comment="wg-edge tunnel (edge VPS = .1)"

/interface wireguard peers
add interface=wg-edge name=edge public-key="+4GZFQH01SVr+UDMyHv/IXGXMTmbS4zIje5/yOgvDW0=" \
    allowed-address=172.16.31.1/32,10.20.0.0/24 comment="edge.xs4some.nl Debian recovery host; key generated on the edge"

/ip route add dst-address=10.20.0.0/24 gateway=wg-edge comment="edge VPS jails (over wg-edge)"

# ----------------------------------------------------------------- firewall
/ip firewall filter
add chain=input action=accept in-interface-list=WAN protocol=udp dst-port=51821 src-address=159.173.148.90 comment="in: WireGuard wg-edge (edge VPS only)" place-before=[find comment="in: drop everything else (WAN)"]
add chain=forward action=accept in-interface=wg-edge out-interface=bridge dst-address=172.16.3.0/24 comment="fwd: edge VPS -> home jails only" place-before=[find comment="fwd: drop everything else"]
add chain=forward action=accept in-interface-list=LAN out-interface=wg-edge comment="fwd: LAN/WireGuard -> edge VPS" place-before=[find comment="fwd: drop everything else"]

# SNMP for metrics on the Debian edge host: the router otherwise only accepts ICMP
# from wg-edge, and the SNMPv3 user `metrics` is restricted to the known collectors.
/snmp community set [find name=metrics] addresses=172.16.3.25/32,172.16.31.1/32
/ip firewall filter
add chain=input action=accept protocol=udp in-interface=wg-edge src-address=172.16.31.1 \
    dst-address=172.16.3.254 dst-port=161 comment="in: SNMP from the Debian edge metrics host" \
    place-before=[find comment="in: drop everything else (WAN)"]

# ------------------------------------------------------------ afterwards
# Hand the router's public key to the edge, then run the edge play again:
#   /interface wireguard print where name=wg-edge
#   -> public-key into edge_wg_router_pubkey in jails/host-config/ansible/host_vars/edge.yaml
#   ansible-playbook -i inventory site.yaml --limit edge --become-method=community.general.doas
# Verify: /interface wireguard peers print where interface=wg-edge shows a recent
# last-handshake, `ping 172.16.31.1` from the router, and from the edge
# `ping 172.16.31.254` and `nc -zv 172.16.3.11 443` (ingress at home).
