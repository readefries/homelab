# RB5009 pre-stage: everything that is safe to load while the UCG Fiber is still the
# router. Nothing here routes, NATs or advertises anything on the LAN yet: the bridge
# keeps switching exactly as it does today, PPPoE and the DHCP servers stay disabled,
# and IP firewall rules only see traffic to/through the router itself, not bridged
# LAN-to-LAN traffic. Run ONCE (the add lines are not idempotent):
#   /import file=rb5009-prestage.rsc verbose=yes
# See router/README.md for the full cutover runbook.

# ------------------------------------------------------------------ cleanup / hardening
# Clients get DNS from the dns jail (172.16.3.7 / ::7) via DHCP and RA, so nothing needs
# the router's own resolver — and an open resolver on the WAN is exactly what earned the
# last KPN abuse call. The router itself still resolves via `servers`.
/ip dns set allow-remote-requests=no

# No /ppp secrets exist, so the L2TP/IPsec server serves nobody — it'd just be a
# listening IPsec endpoint on the WAN. Remote access is WireGuard (rb5009-wireguard.rsc).
/interface l2tp-server server set enabled=no

# Keep WAN membership exactly what this file says, not whatever detect-internet guesses.
/interface detect-internet set detect-interface-list=none

/ip service set telnet disabled=yes
/ip service set ftp disabled=yes
/ip service set api disabled=yes
/ip service set api-ssl disabled=yes
# No per-service `address=` restriction for ssh/winbox/www: RouterOS 7.24 deprecated
# that property and refuses to set it ("this is configured elsewhere"). The input-chain
# WAN drop below is what keeps them off the internet.

# Back To Home users have allow-lan=yes, so keep that working once the input chain
# below starts dropping non-LAN traffic. No-op if BTH's interface doesn't exist.
:do { /interface list member add interface=back-to-home-vpn list=LAN comment="BTH VPN users" } on-error={}

# The old IPv6 bits: a DHCPv6 client on a since-deleted PPPoE interface, a DHCPv6
# server on a pool that doesn't exist, and RAs on ALL interfaces with the managed flag
# set (telling clients to go ask a DHCPv6 server that isn't there). All replaced below.
/ipv6 dhcp-client remove [find comment="ipv6 kpn"]
/ipv6 dhcp-server remove [find name=dhcpv6]
/ipv6 nd set [find default=yes] disabled=yes

# ------------------------------------------------------------------------- KPN WAN
# KPN FTTH: internet is PPPoE on VLAN 6. The username/password are not checked
# (anything works); internet/internet is the convention. Baby jumbo frames (RFC 4638):
# PPPoE runs at a full 1500 MTU, which needs 1508 on the VLAN and 1512 on the port
# underneath it (the port already has mtu=1512 from the earlier attempt).
/interface vlan add interface=sfp-sfpplus name=vlan6-kpn vlan-id=6 mtu=1508 comment="KPN internet"
/interface pppoe-client add name=pppoe-kpn interface=vlan6-kpn user=internet password=internet \
    add-default-route=yes use-peer-dns=no max-mtu=1500 max-mru=1500 disabled=yes comment="KPN"
/interface list member add interface=pppoe-kpn list=WAN

# The /48 only gets routed to us after a DHCPv6 prefix-delegation request over PPPoE.
# This is WAN-side only: the LAN gets RA/SLAAC, no DHCPv6 (see the cutover script).
# add-default-route takes the IPv6 default from this exchange, so the router does not
# need to accept RAs on any interface.
/ipv6 dhcp-client add interface=pppoe-kpn request=prefix pool-name=kpn-pd pool-prefix-length=64 \
    add-default-route=yes use-peer-dns=no disabled=yes comment="KPN /48 prefix delegation"

# -------------------------------------------------------------------- IPv4 DHCP (off)
# DHCP covers the bottom /23. Skips .1-.19 and .244: mnemonic pins 172.16.0.8 (rge0) and
# 172.16.0.244 (rge1) statically, inside what used to be the UCG's pool. conflict
# detection (on by default in v7) ARP-pings before offering, as a second line.
/ip pool add name=lan ranges=172.16.0.20-172.16.0.243,172.16.0.245-172.16.1.250
/ip dhcp-server add name=lan interface=bridge address-pool=lan lease-time=12h disabled=yes
# The existing network entry already has gateway .254, DNS .7 and option 43. The
# UniFi option is updated by rb5009-unifi-controller.rsc to 172.16.31.1.

# ----------------------------------------------------------------- IPv4 firewall
/ip firewall filter
add chain=input action=accept connection-state=established,related,untracked comment="in: established/related"
add chain=input action=drop connection-state=invalid comment="in: drop invalid"
add chain=input action=accept protocol=icmp comment="in: all ICMP"
add chain=input action=accept in-interface-list=LAN comment="in: LAN"
add chain=input action=drop comment="in: drop everything else (WAN)"
add chain=forward action=fasttrack-connection connection-state=established,related comment="fwd: fasttrack"
add chain=forward action=accept connection-state=established,related,untracked comment="fwd: established/related"
add chain=forward action=drop connection-state=invalid comment="fwd: drop invalid"
add chain=forward action=accept protocol=icmp comment="fwd: all ICMP"
# Explicit, ahead of the dstnat accept: UPnP is on, so any LAN device could map 53 from
# the WAN itself, and the rule below would accept it. KPN's abuse desk has flagged an
# open resolver here before. Same pair as the IPv6 forward chain.
add chain=forward action=drop in-interface-list=WAN protocol=udp dst-port=53 comment="fwd: NEVER serve DNS to the internet (KPN abuse)"
add chain=forward action=drop in-interface-list=WAN protocol=tcp dst-port=53 comment="fwd: NEVER serve DNS to the internet (KPN abuse)"
add chain=forward action=accept connection-nat-state=dstnat comment="fwd: port forwards (see NAT)"
add chain=forward action=accept in-interface-list=LAN out-interface-list=WAN comment="fwd: LAN -> internet"
add chain=forward action=drop comment="fwd: drop everything else"

# Port forwards, mirroring the UCG's. They match the fixed public IPv4 86.83.157.220,
# which also covers LAN clients connecting to the public IP (hairpin) — the srcnat rule
# after it makes those replies come back through the router. Until 2026-11-28 they
# matched `dst-address-type=local dst-address=!172.16.0.0/22`, i.e. EVERY router address
# outside the LAN: the guest VLAN gateway, wg-home and wg-edge included. So guest
# devices and the edge VPS could reach mnemonic's ssh through the router's own address,
# and "fwd: port forwards" comes before the guest isolation rules. Applied live with
# `set [find comment=...] dst-address=86.83.157.220 !dst-address-type`.
# TCP only, except 443/udp for HTTP/3 (Caddy speaks QUIC); the UCG's UDP forwards on 80
# and 22 never had a listener behind them.
/ip firewall nat
add chain=srcnat action=masquerade out-interface-list=WAN comment="masquerade to KPN"
add chain=srcnat action=masquerade src-address=172.16.0.0/22 dst-address=172.16.0.0/22 out-interface=bridge comment="hairpin"
add chain=dstnat action=dst-nat dst-address=86.83.157.220 protocol=tcp dst-port=80 to-addresses=172.16.3.11 comment="http -> ingress"
add chain=dstnat action=dst-nat dst-address=86.83.157.220 protocol=tcp dst-port=443 to-addresses=172.16.3.11 comment="https -> ingress"
add chain=dstnat action=dst-nat dst-address=86.83.157.220 protocol=udp dst-port=443 to-addresses=172.16.3.11 comment="http/3 -> ingress"
add chain=dstnat action=dst-nat dst-address=86.83.157.220 protocol=tcp dst-port=22 to-addresses=172.16.0.8 comment="ssh -> mnemonic"

# UPnP IGD, for gaming consoles and Syncthing (its jail, 172.16.3.13, maps 22000 itself).
# Any LAN device can open IPv4 ports with this; the dynamic dstnat rules it creates are
# let through by the "fwd: port forwards" accept above (connection-nat-state=dstnat).
# IPv4 only: RouterOS UPnP doesn't open IPv6 pinholes, so IPv6 inbound stays exactly
# the explicit allow list below. The `bridge` internal entry already exists from the
# switch-era config; it's re-added here so this file doesn't depend on that.
/ip upnp interfaces remove [find]
/ip upnp interfaces add interface=bridge type=internal
/ip upnp interfaces add interface=pppoe-kpn type=external
/ip upnp set enabled=yes allow-disable-external-interface=no show-dummy-rule=no

# Only matters if PPPoE ever falls back to 1492 (baby jumbo not negotiated); a no-op
# at a full 1500.
/ip firewall mangle
add chain=forward action=change-mss new-mss=clamp-to-pmtu out-interface=pppoe-kpn protocol=tcp tcp-flags=syn passthrough=yes comment="MSS clamp"

# ----------------------------------------------------------------- IPv6 firewall
# No NAT on IPv6: every LAN host is globally addressable, so this forward chain IS the
# exposure. Default-deny inbound; open only what the zone publishes. The IPv6 abuse
# reports (NTP, DNS) were exactly hosts answering from the internet because nothing
# stood in front of them.
/ipv6 firewall filter
add chain=input action=accept connection-state=established,related,untracked comment="in: established/related"
add chain=input action=drop connection-state=invalid comment="in: drop invalid"
add chain=input action=accept protocol=icmpv6 comment="in: all ICMPv6"
add chain=input action=accept protocol=udp dst-port=33434-33534 comment="in: traceroute"
add chain=input action=accept protocol=udp dst-port=546 src-address=fe80::/10 comment="in: DHCPv6-PD replies from KPN"
add chain=input action=accept in-interface-list=LAN comment="in: LAN"
add chain=input action=drop comment="in: drop everything else (WAN)"
add chain=forward action=accept connection-state=established,related,untracked comment="fwd: established/related"
add chain=forward action=drop connection-state=invalid comment="fwd: drop invalid"
add chain=forward action=drop src-address-list=bad_ipv6 comment="fwd: bogon source"
add chain=forward action=drop dst-address-list=bad_ipv6 comment="fwd: bogon destination"
add chain=forward action=accept protocol=icmpv6 comment="fwd: all ICMPv6"
# Redundant with the final drop today, on purpose: this must keep holding even if a
# broader accept is ever added above that final rule. Placed before every allow.
add chain=forward action=drop in-interface-list=WAN protocol=udp dst-port=53 comment="fwd: NEVER serve DNS to the internet (KPN abuse)"
add chain=forward action=drop in-interface-list=WAN protocol=tcp dst-port=53 comment="fwd: NEVER serve DNS to the internet (KPN abuse)"
# Every public name's AAAA is the ingress jail itself (::11), so it's allowed directly.
add chain=forward action=accept in-interface-list=WAN dst-address=2a02:a457:f2c0::11 protocol=tcp dst-port=80,443 comment="fwd: http/https -> ingress"
add chain=forward action=accept in-interface-list=WAN dst-address=2a02:a457:f2c0::11 protocol=udp dst-port=443 comment="fwd: http/3 -> ingress"
# mnemonic's SLAAC (EUI-64, stable) address — the IPv6 twin of the IPv4 ssh forward.
add chain=forward action=accept in-interface-list=WAN dst-address=2a02:a457:f2c0:0:8647:9ff:fe4c:2e25 protocol=tcp dst-port=22 comment="fwd: ssh -> mnemonic"
add chain=forward action=accept in-interface-list=LAN out-interface-list=WAN comment="fwd: LAN -> internet"
add chain=forward action=drop comment="fwd: drop everything else"

/ipv6 firewall mangle
add chain=forward action=change-mss new-mss=clamp-to-pmtu out-interface=pppoe-kpn protocol=tcp tcp-flags=syn passthrough=yes comment="MSS clamp"
