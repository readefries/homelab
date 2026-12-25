# RB5009 cutover: turns the switch into the router. Run only AFTER the UCG Fiber is
# powered off (or after a reset) and KPN's fibre box is cabled to ether1 — see the runbook
# in router/README.md. Requires rb5009-prestage.rsc to have been imported first.
#
# Import it from a file, not by pasting over ssh/winbox: it removes the old
# management address (172.16.0.1, or 192.168.88.1 after a reset) as its last step, and a pasted session would be cut
# off halfway through. An /import keeps running on the router regardless.
#   /import file=rb5009-cutover.rsc verbose=yes
# Then reconnect on 172.16.3.254.

# ----------------------------------------------------------------- WAN port
# ether1 itself is set up in rb5009-prestage.rsc. The SFP+ cage is empty and unused.
/interface ethernet set [find default-name=sfp-sfpplus1] disabled=yes comment="unused"

# Needed for the guest VLAN to be isolated; off in MikroTik's default configuration.
/interface bridge set [find name=bridge] vlan-filtering=yes

# --------------------------------------------------------------------- IPv4
# Take over the gateway address everything on the LAN already uses (the DHCP
# network's gateway, static configs).
/ip address add address=172.16.3.254/22 interface=bridge comment="LAN gateway"
/ip route remove [find dst-address=0.0.0.0/0 gateway=172.16.3.254]
/ip dhcp-relay remove [find name=relay1]
/ip dhcp-server remove [find name=private]
# MikroTik's default DHCP server on the same bridge, only there after a reset.
/ip dhcp-server remove [find name=defconf]
/ip dhcp-server network remove [find address=192.168.88.0/24]
/ip pool remove [find name=default-dhcp]
/ip settings set ip-forward=yes
/interface pppoe-client enable pppoe-kpn
/ip dhcp-server enable lan

# --------------------------------------------------------------------- IPv6
# Two prefixes on the LAN. The ULA fd6d:b845:4ec3::/64 is ours and never changes: the
# containers' static addresses (AdGuard's ::7) live in it, so they don't depend on the
# provider. The global /64 is for internet access only.
#
# RA only, no DHCPv6: SLAAC for addresses (managed=no), RDNSS for DNS (other=no — no
# DHCPv6 server to ask for "other" config either). DNS is AdGuard (::7).
/ipv6 settings set accept-router-advertisements=no
/ipv6 dhcp-client enable [find comment="KPN /48 prefix delegation"]
/ipv6 address add address=2a02:a457:f2c0::1/64 interface=bridge advertise=yes comment="LAN /64 (subnet 0 of the KPN /48)"
/ipv6 address add address=fd6d:b845:4ec3::1/64 interface=bridge advertise=yes comment="LAN ULA /64"
# A ULA source can't be answered from the internet: refuse at once instead of a timeout.
/ipv6 firewall filter add chain=forward action=reject reject-with=icmp-no-route src-address=fd6d:b845:4ec3::/48 \
    out-interface-list=WAN comment="fwd: ULA never to the internet" place-before=[find comment="fwd: all ICMPv6"]
/ipv6 nd add interface=bridge managed-address-configuration=no other-configuration=no \
    advertise-dns=yes dns=fd6d:b845:4ec3::7 advertise-mac-address=yes hop-limit=64

# Not the default (infinity): clients must forget a provider prefix that is gone.
/ipv6 nd prefix default set preferred-lifetime=1h valid-lifetime=2h

# ------------------------------------------------------------------ last
# Drop the old management address. Done last because this is what ends the
# session if you were connected on it.
/ip address remove [find address="172.16.0.1/22"]
/ip address remove [find address="192.168.88.1/24"]
