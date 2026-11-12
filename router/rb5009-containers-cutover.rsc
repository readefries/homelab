# Cutover: move the adguard and mosquitto containers from their staging addresses to
# the ones the dns and mqtt jails hold today (172.16.3.7 / ::7 and 172.16.3.15 /
# ::15). Every client already points at those — DHCP and RA hand out .7 / ::7, all
# MQTT clients use .15 — so nothing else changes on cutover.
#
# ORDER MATTERS. The jails must be stopped first (on mnemonic), so their address
# aliases are gone before the router claims the same IPs; otherwise two hosts answer
# ARP/NDP for one address. On mnemonic:
#     sudo bastille stop dns
#     sudo bastille stop mqtt
# then, on the router:
#     /import file=rb5009-containers-cutover.rsc verbose=yes
#
# Rollback (also in router/README.md, "Containers"): run
# rb5009-containers-rollback.rsc on the router, then `bastille start dns` and
# `bastille start mqtt` on mnemonic.

/container stop adguard,mosquitto
:delay 5s

/interface veth
set [find name=veth-adguard] address=172.16.3.7/22,2a02:a457:f2c0::7/64 \
    comment="container: adguard (was the dns jail's address)"
set [find name=veth-mosquitto] address=172.16.3.15/22,2a02:a457:f2c0::15/64 \
    comment="container: mosquitto (was the mqtt jail's address)"

# The router's own neighbour caches still map the old IPs to mnemonic's MAC; drop
# them so the router (gateway for WireGuard clients and the DNS hijack NAT) learns
# the containers' MACs right away instead of after the cache times out.
/ip arp remove [find address=172.16.3.7 dynamic=yes]
/ip arp remove [find address=172.16.3.15 dynamic=yes]
/ipv6 neighbor remove [find address=2a02:a457:f2c0::7]
/ipv6 neighbor remove [find address=2a02:a457:f2c0::15]

/container start adguard,mosquitto
