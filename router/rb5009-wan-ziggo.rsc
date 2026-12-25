# Moves the WAN from KPN (PPPoE on VLAN 6) to Ziggo (plain DHCP), on the running router.
# NOT RUN YET. The Ziggo modem has to be in bridge mode. Run it once, from the LAN, over
# IPv4, with a fresh backup on Filen. The runbook is in router/README.md ("Move to Ziggo"):
#   /import file=rb5009-wan-ziggo.rsc verbose=yes
# Internet is down from the import until the modem is on ether1 and has given a lease. The
# LAN, DNS rewrites, the containers and router access keep working: they use IPv4 and the
# ULA (fd6d:b845:4ec3::/48), which don't change.
#
# Ziggo gives no fixed IPv4 and a /56. Nothing in the setup may depend on either:
# - wg-edge: the router dials the edge's fixed address.
# - wg-home clients: they use mnemonic.xs4some.nl, which the DHCP client's script updates at
#   deSEC on every new lease (rb5009-ddns.rsc, import that first).
# - LAN: internet addresses come from the delegated prefix, everything internal from the ULA.
#
# Rollback, with the KPN cable back in ether1: restore the backup made before this.

# --------------------------------------------------------------------- KPN off
/ipv6 dhcp-client disable [find interface=pppoe-kpn]
/interface pppoe-client disable [find name=pppoe-kpn]
/interface vlan disable [find name=vlan6-kpn]
/interface list member remove [find interface=pppoe-kpn list=WAN]
/ip dhcp-client remove [find interface=vlan6-kpn]

# ------------------------------------------------------------------ ether1 = WAN
# In the WAN list (firewall, masquerade) BEFORE it gets an address.
/interface list member add interface=ether1 list=WAN
/interface ethernet set [find default-name=ether1] mtu=1500 comment="Ziggo (modem in bridge mode)"
/ip upnp interfaces remove [find interface=pppoe-kpn]
/ip upnp interfaces add interface=ether1 type=external
/ip firewall mangle set [find comment="MSS clamp"] out-interface=ether1
/ipv6 firewall mangle set [find comment="MSS clamp"] out-interface=ether1
/queue simple set [find name=limit-200mbit-upload] dst=ether1
/tool graphing interface set [find interface=pppoe-kpn] interface=ether1

# ------------------------------------------------------------------------ IPv4
# The script runs on every lease change; $bound is 1 when there is an address.
/ip dhcp-client add interface=ether1 add-default-route=yes use-peer-dns=no use-peer-ntp=no \
    comment="Ziggo" script=":if (\$bound = 1) do={ :delay 5s; /system script run ddns-desec }"

# ------------------------------------------------------------------------ IPv6
# The LAN keeps its ULA. Its global /64 now comes from the pool, so it follows the prefix.
# WireGuard clients only need the ULA.
/ipv6 address remove [find comment~"KPN /48"]
/ipv6 dhcp-client add interface=ether1 request=prefix prefix-hint=::/56 pool-name=ziggo-pd \
    pool-prefix-length=64 add-default-route=yes use-peer-dns=no comment="Ziggo /56 prefix delegation"
/ipv6 address add address=::1/64 from-pool=ziggo-pd interface=bridge advertise=yes comment="LAN /64 (from the Ziggo /56)"

# KPN's prefix will belong to somebody else: forget it everywhere.
/interface wireguard peers set [find name=hendrik-phone] allowed-address=172.16.30.2/32,fd6d:b845:4ec3:30::2/128
/interface wireguard peers set [find name=hendrik-laptop] allowed-address=172.16.30.3/32,fd6d:b845:4ec3:30::3/128
# Takes effect when the container restarts (runbook).
/interface veth set [find name=veth-adguard] address=172.16.3.7/22,fd6d:b845:4ec3::7/64
