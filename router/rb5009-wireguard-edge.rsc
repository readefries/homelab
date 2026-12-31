# RB5009 wg-edge: site-to-site WireGuard to the edge VPS (edge.xs4some.nl, OVH),
# which runs the services (linux/).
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
# - The router dials out (persistent-keepalive) to the edge's fixed IPv4 159.173.148.90,
#   UDP 51821. The home address may change, so the edge has no endpoint for the router and
#   learns it from the handshake. No input rule needed: replies are "established".
# - Tunnel 172.16.31.0/24: router .254, edge .1. IPv4 only for now.
# - Allowed: edge -> home services (172.16.3.0/24: the containers on the router, which
#   Caddy and Telegraf on the edge use), and LAN/wg-home -> edge.
# - Keys: the router's private key is generated here (private-key=auto); the edge's
#   lives only on the edge. Only public keys are in this repo. The edge needs the
#   router's public key afterwards (see the last section).

# ---------------------------------------------------------------- interface
/interface wireguard add name=wg-edge listen-port=51821 mtu=1420 comment="site-to-site to the edge VPS (see router/rb5009-wireguard-edge.rsc)"
/ip address add address=172.16.31.254/24 interface=wg-edge comment="wg-edge tunnel (edge VPS = .1)"

/interface wireguard peers
add interface=wg-edge name=edge public-key="+4GZFQH01SVr+UDMyHv/IXGXMTmbS4zIje5/yOgvDW0=" \
    endpoint-address=159.173.148.90 endpoint-port=51821 persistent-keepalive=25s \
    allowed-address=172.16.31.1/32 comment="edge.xs4some.nl Debian host; key generated on the edge"

# ----------------------------------------------------------------- firewall
/ip firewall filter
add chain=forward action=accept in-interface=wg-edge out-interface=bridge dst-address=172.16.3.0/24 comment="fwd: edge VPS -> home services only" place-before=[find comment="fwd: drop everything else"]
add chain=forward action=accept in-interface-list=LAN out-interface=wg-edge comment="fwd: LAN/WireGuard -> edge VPS" place-before=[find comment="fwd: drop everything else"]

# SNMP for metrics on the Debian edge host: the router otherwise only accepts ICMP
# from wg-edge, and the SNMPv3 user `metrics` is restricted to it (rb5009-snmp.rsc).
/ip firewall filter
add chain=input action=accept protocol=udp in-interface=wg-edge src-address=172.16.31.1 \
    dst-address=172.16.3.254 dst-port=161 comment="in: SNMP from the Debian edge metrics host" \
    place-before=[find comment="in: drop everything else (WAN)"]

# ------------------------------------------------------------ afterwards
# Hand the router's public key to the edge, then run the linux play again:
#   /interface wireguard print where name=wg-edge
#   -> public-key into edge_wg_router_pubkey in ansible/host_vars/edge_linux.yaml
#   ansible-playbook -i inventory site.yaml --tags linux --limit edge_linux
# And the preshared key the role generated, so that recorded traffic stays protected
# against a break of WireGuard's own key exchange (not post-quantum). Both ends must match:
#   sudo cat /etc/wireguard/wg0.psk        (on the edge)
#   /interface wireguard peers set [find name=edge] preshared-key="..."
# Verify: /interface wireguard peers print where interface=wg-edge shows a recent
# last-handshake, `ping 172.16.31.1` from the router, and from the edge
# `ping 172.16.31.254` and `nc -zv 172.16.3.15 1883` (Mosquitto).
