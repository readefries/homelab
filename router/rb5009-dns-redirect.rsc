# Redirect plain DNS that LAN clients send to hard-coded public resolvers (Google)
# to AdGuard instead, so blocklists/rewrites apply to devices that ignore the
# DHCP/RA-provided resolver. Run once after rb5009-cutover.rsc:
#   /import file=rb5009-dns-redirect.rsc verbose=yes
#
# Port 53 only. DoH (443) and DoT (853) to dns.google can't be redirected like this
# (TLS would fail on the hostname), so a client using those still bypasses it.
#
# To redirect another resolver too, add it to the list — nothing else changes:
#   /ip firewall address-list add list=hijacked-dns address=1.1.1.1
#   /ipv6 firewall address-list add list=hijacked-dns address=2606:4700:4700::1111/128

# --------------------------------------------------------------------------- IPv4
/ip firewall address-list
add list=hijacked-dns address=8.8.8.8 comment="Google DNS"
add list=hijacked-dns address=8.8.4.4 comment="Google DNS"

# AdGuard itself is excluded so it can never loop into itself (it forwards to
# Quad9 over DoT on 853 today, so it wouldn't match anyway).
#
# No extra srcnat needed: the existing "hairpin" masquerade (LAN -> LAN out the bridge)
# already rewrites these, so the reply comes back through the router and the client
# sees it come from 8.8.8.8. Side effect: AdGuard logs these queries as coming from
# the router (172.16.3.254), not the client.
/ip firewall nat
add chain=dstnat action=dst-nat in-interface=bridge src-address=!172.16.3.7 dst-address-list=hijacked-dns protocol=udp dst-port=53 to-addresses=172.16.3.7 comment="redirect Google DNS -> AdGuard"
add chain=dstnat action=dst-nat in-interface=bridge src-address=!172.16.3.7 dst-address-list=hijacked-dns protocol=tcp dst-port=53 to-addresses=172.16.3.7 comment="redirect Google DNS -> AdGuard"

# --------------------------------------------------------------------------- IPv6
/ipv6 firewall address-list
add list=hijacked-dns address=2001:4860:4860::8888/128 comment="Google DNS"
add list=hijacked-dns address=2001:4860:4860::8844/128 comment="Google DNS"

/ipv6 firewall nat
add chain=dstnat action=dst-nat in-interface=bridge src-address=!fd6d:b845:4ec3::7/128 dst-address-list=hijacked-dns protocol=udp dst-port=53 to-address=fd6d:b845:4ec3::7/128 comment="redirect Google DNS -> AdGuard"
add chain=dstnat action=dst-nat in-interface=bridge src-address=!fd6d:b845:4ec3::7/128 dst-address-list=hijacked-dns protocol=tcp dst-port=53 to-address=fd6d:b845:4ec3::7/128 comment="redirect Google DNS -> AdGuard"
# IPv6 has no hairpin rule yet (nothing else needed one): without this, ::7 would answer
# the client directly from ::7 and the client would drop a reply it expected from Google.
# Only redirected traffic is routed back out the bridge; ordinary LAN -> ::7 is bridged
# and never reaches this rule. Matching on "not ULA" keeps it independent of the provider's
# prefix, and leaves WireGuard clients (ULA) their own address in AdGuard's log.
add chain=srcnat action=masquerade src-address=!fd6d:b845:4ec3::/48 dst-address=fd6d:b845:4ec3::7/128 out-interface=bridge comment="hairpin for the DNS redirect"

# The IPv6 forward chain only lets LAN -> WAN through before its final drop. The
# redirected traffic goes LAN -> LAN through the router, so it needs its own accept,
# placed above that drop. Same idea as IPv4's "fwd: port forwards" rule.
/ipv6 firewall filter
add chain=forward action=accept connection-nat-state=dstnat comment="fwd: DNS redirect (dstnat)" place-before=[find chain=forward comment="fwd: drop everything else"]
