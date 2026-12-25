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
# Take over the gateway address everything on the LAN already uses (mnemonic's static
# defaultrouter, the DHCP network's gateway).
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
# The LAN /64 has to be subnet 0 of the /48 (2a02:a457:f2c0::/64): the jails' static
# addresses (::5, ::7, ::11) and the published AAAA records all live in it. KPN's /48 is
# fixed, so this is a static address rather than from-pool (which only *usually*
# picks subnet 0).
#
# RA only, no DHCPv6: SLAAC for addresses (managed=no), RDNSS for DNS (other=no — no
# DHCPv6 server to ask for "other" config either). DNS is the dns jail directly (::7);
# ::5 (the CARP VIP) would just add a pf hop now that there's one host.
/ipv6 settings set accept-router-advertisements=no
/ipv6 dhcp-client enable [find comment="KPN /48 prefix delegation"]
/ipv6 address add address=2a02:a457:f2c0::1/64 interface=bridge advertise=yes comment="LAN /64 (subnet 0 of the KPN /48)"
/ipv6 nd add interface=bridge managed-address-configuration=no other-configuration=no \
    advertise-dns=yes dns=2a02:a457:f2c0::7 advertise-mac-address=yes hop-limit=64

# ------------------------------------------------------------------ last
# Drop the old management address. Done last because this is what ends the
# session if you were connected on it.
/ip address remove [find address="172.16.0.1/22"]
/ip address remove [find address="192.168.88.1/24"]
