# RB5009 guest Wi-Fi: an isolated 172.16.20.0/24 network on VLAN 20, trunked on
# ether2 and ether3 (the two UniFi AP uplinks — gongkast/ether2, wurkplak/ether3,
# confirmed via DHCP hostname + bridge host table on 2026-10-08). Guests get internet
# only: no LAN reachability (including no internal DNS — they get public resolvers
# directly), capped at 50Mbit/50Mbit shared across all guest devices combined. Run
# once:
#   /import file=rb5009-guest-vlan.rsc verbose=yes
#
# AFTER this import: in the UniFi controller, create a new WiFi network with VLAN ID
# 20 (SSID "xs4some.guest", WPA2/3 personal, Client Device Isolation ON), and apply it
# to the APs. See freebsd-final:jails/unifi/README.md. No controller-side VLAN/port-profile change
# is needed on the APs themselves beyond the network's VLAN ID — gongkast and
# wurkplak's uplink ports only need tagged-VLAN-20 added, which this script does on
# the RB5009 side; the AP's own LAN port is already trunk-capable by default.
#
# IPv6: deliberately not given to guests. The LAN's IPv6 has no NAT (the firewall IS
# the exposure, see prestage/cutover), and guest devices still get full IPv4 internet
# over NAT either way — skipping IPv6 here avoids a second exposure surface for a
# network that's supposed to do nothing but basic browsing.

# --------------------------------------------------------- bridge VLAN table
# bridge-level vlan-filtering + ingress-filtering are already on (see router/README.md
# Open Items) — a port not listed as tagged/untagged for VLAN 20 correctly drops any
# stray tagged-20 frames rather than silently passing them. "bridge" itself needs to
# carry the tag too, so the router's own vlan-guest interface below can use it.
/interface bridge vlan
add bridge=bridge vlan-ids=20 tagged=bridge,ether2,ether3 comment="Guest WiFi VLAN (gongkast/wurkplak uplinks)"

# ---------------------------------------------------------------- interface + address
/interface vlan add interface=bridge name=vlan-guest vlan-id=20 comment="Guest WiFi"
/ip address add address=172.16.20.254/24 interface=vlan-guest comment="Guest WiFi gateway"
/interface list add name=GUEST comment="Guest WiFi (isolated, capped) - deliberately NOT a member of LAN"
/interface list member add interface=vlan-guest list=GUEST

# ---------------------------------------------------------------------------- DHCP
# Public DNS directly (Quad9), not the dns jail: guests have zero reachability to
# anything internal, DNS included. Short lease: guest devices come and go, no reason
# to hold addresses.
/ip pool add name=guest ranges=172.16.20.10-172.16.20.250
/ip dhcp-server add name=guest interface=vlan-guest address-pool=guest lease-time=2h disabled=no
/ip dhcp-server network add address=172.16.20.0/24 gateway=172.16.20.254 dns-server=9.9.9.9,149.112.112.112 comment="Guest WiFi"

# ------------------------------------------------------------------------- firewall
# Router access: only what guests actually need (DHCP requests). ssh/winbox/www/api
# stay unreachable from GUEST purely by omission — it's not a member of the LAN
# interface-list, and nothing below adds an accept for it, so the existing final
# "drop everything else" catches it same as WAN traffic does.
/ip firewall filter
add chain=input action=accept in-interface-list=GUEST protocol=udp dst-port=67 comment="in: GUEST DHCP requests" place-before=[find chain=input comment="in: drop everything else (WAN)"]

# Internet only. The two isolation drops are redundant with the final "drop
# everything else" today, on purpose — same reasoning as the IPv6 DNS-abuse rule in
# prestage: they must keep holding even if a broader allow is added above the final
# drop later for some other reason.
add chain=forward action=accept in-interface-list=GUEST out-interface-list=WAN comment="fwd: GUEST -> internet" place-before=[find chain=forward comment="fwd: drop everything else"]
add chain=forward action=drop in-interface-list=GUEST out-interface-list=LAN comment="fwd: drop GUEST -> LAN (isolation)" place-before=[find chain=forward comment="fwd: drop everything else"]
add chain=forward action=drop in-interface-list=GUEST dst-address=172.16.0.0/22 comment="fwd: drop GUEST -> LAN subnet (isolation, belt+braces)" place-before=[find chain=forward comment="fwd: drop everything else"]

/ip firewall nat
add chain=srcnat action=masquerade src-address=172.16.20.0/24 out-interface-list=WAN comment="masquerade guest -> KPN"

# ------------------------------------------------------------------------------ cap
# 50Mbit/50Mbit (down/up), shared across every guest device at once, not 50M each.
# For a per-device cap instead, this would need a queue tree + PCQ rather than one
# simple queue on the whole /24 — ask if that's what's wanted instead.
/queue simple add name=guest-cap target=172.16.20.0/24 max-limit=50M/50M comment="Guest WiFi cap, shared"
