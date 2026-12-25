# A LAN address for the services that run on the edge VPS.
#
# Why: the edge's services lived in 10.20.0.0/24 then. A phone on mobile data gets a carrier address
# like 10.180.x.x/8, whose on-link route covers ALL of 10.0.0.0/8, so it sends traffic for
# the private edge network out over cellular instead of to this router, even while it is on wifi (found
# 2026-12-02 on the Jolla: the Immich app timed out until the modem was off). AdGuard now
# answers 172.16.3.50 for the edge-hosted names, an address no carrier route can capture,
# and this script forwards it to the edge ingress.
#
#   client (LAN or WireGuard) -> 172.16.3.50:80,443 -> dst-nat -> 172.16.31.1 over wg-edge
#
# No masquerade: the edge sees the client's real LAN/WireGuard address, so the @lan guards in
# the Caddyfile keep working, and replies come back through this router (the edge routes
# 172.16.0.0/22 and 172.16.30.0/24 into the tunnel). The forward rule "fwd: LAN/WireGuard ->
# edge VPS" already allows the traffic. The address is a /32 on the bridge, which makes the
# router answer ARP for it. Nothing listens on 80/443 on the router itself.
#
# The names live in router/adguard/AdGuardHome.yaml (rewrites -> 172.16.3.50).
# Rollback: disable the entries below or restore the previous edge WireGuard address.

/ip address
add address=172.16.3.50/32 interface=bridge comment="edge services VIP (dst-nat to the edge ingress), see rb5009-edge-vip.rsc"
/ip firewall nat
add chain=dstnat action=dst-nat dst-address=172.16.3.50 protocol=tcp dst-port=80,443 \
    to-addresses=172.16.31.1 in-interface-list=LAN comment="edge VIP tcp 80/443 -> Debian ingress (172.16.31.1)"
add chain=dstnat action=dst-nat dst-address=172.16.3.50 protocol=udp dst-port=443 \
    to-addresses=172.16.31.1 in-interface-list=LAN comment="edge VIP udp 443 (HTTP/3) -> Debian ingress (172.16.31.1)"
