# RB5009 WireGuard: remote access to the home LAN, replacing Tailscale (and, once this
# works, MikroTik's Back To Home). Lives on the router so it depends on no other host.
#
#   /import file=rb5009-wireguard.rsc verbose=yes
#
# Run-once like the other scripts (`add` lines aren't idempotent).
#
# Design:
# - wg-home on UDP 51820, reachable on mnemonic.xs4some.nl, which the router keeps up
#   to date at deSEC (rb5009-ddns.rsc), because the home address may change.
# - Tunnel addresses 172.16.30.0/24 and fd6d:b845:4ec3:30::/64, router at .254 / ::1 —
#   same shape as the guest VLAN's 172.16.20.0/24. The IPv6 /64 is subnet 0x30 of
#   the home ULA /48 (README, "Design"), so it already matches the "fd6d:b845:4ec3::/48 = LAN" check in
#   AdGuard's allowed_clients. The IPv4 /24 is outside the LAN /22, so those checks list it
#   explicitly (linux/caddy/Caddyfile, router/adguard/AdGuardHome.yaml).
# - SPLIT tunnel: clients route only the LAN, the tunnel range and the /48 through home.
#   Plus the edge tunnel 172.16.31.0/24, for Syncthing on the edge. LAN-only names on the
#   edge resolve to 172.16.3.50 on the router (rb5009-edge-vip.rsc). After changing
#   client-allowed-address, devices need a new config (router/wg-client-config.sh).
#   Everything else goes out directly, so internet on the phone keeps working while home
#   is down. DNS is AdGuard, so filtering and the LAN-only names (immich, grafana,
#   syncthing, ...) work through the tunnel.
# - wg-home joins the LAN interface list: tunnel clients get what a device on the home
#   WiFi gets (router admin included), no more and no less. The forward chain only ever
#   accepted LAN -> WAN, because bridge-internal traffic is never routed; wg-home ->
#   bridge is routed, so it needs its own accept rule.
# - Client keys are generated ON the router (private-key=auto) and handed to the device
#   as a QR code. Nothing secret ends up in this repo.

# ---------------------------------------------------------------- interface
/interface wireguard add name=wg-home listen-port=51820 mtu=1420 comment="remote access (see router/README.md)"
/ip address add address=172.16.30.254/24 interface=wg-home comment="WireGuard clients"
/ipv6 address add address=fd6d:b845:4ec3:30::1/64 interface=wg-home advertise=no comment="WireGuard clients (subnet 0x30 of the ULA)"
/interface list member add interface=wg-home list=LAN comment="WireGuard clients = LAN"

# ----------------------------------------------------------------- firewall
/ip firewall filter
add chain=input action=accept in-interface-list=WAN protocol=udp dst-port=51820 comment="in: WireGuard" place-before=[find comment="in: drop everything else (WAN)"]
add chain=forward action=accept in-interface=wg-home out-interface=bridge comment="fwd: WireGuard -> LAN" place-before=[find comment="fwd: drop everything else"]

/ipv6 firewall filter
add chain=input action=accept in-interface-list=WAN protocol=udp dst-port=51820 comment="in: WireGuard" place-before=[find comment="in: drop everything else (WAN)"]
add chain=forward action=accept in-interface=wg-home out-interface=bridge comment="fwd: WireGuard -> LAN" place-before=[find comment="fwd: drop everything else"]

# -------------------------------------------------------------------- peers
# One peer per DEVICE, never shared: a lost phone is then one `remove`, not a re-key of
# the whole family. Addresses are handed out by hand; keep the table in router/README.md
# in sync. To add one later, copy a line and bump .N / ::N.
#
# Get a device's config file for the WireGuard app (run on your own machine):
#   router/wg-client-config.sh hendrik-phone
/interface wireguard peers
add interface=wg-home name=hendrik-phone private-key=auto allowed-address=172.16.30.2/32,fd6d:b845:4ec3:30::2/128 \
    client-address=172.16.30.2/32,fd6d:b845:4ec3:30::2/128 \
    client-dns=172.16.3.7,fd6d:b845:4ec3::7 client-endpoint=mnemonic.xs4some.nl \
    client-allowed-address=172.16.0.0/22,172.16.30.0/24,172.16.31.0/24,fd6d:b845:4ec3::/48
add interface=wg-home name=hendrik-laptop private-key=auto allowed-address=172.16.30.3/32,fd6d:b845:4ec3:30::3/128 \
    client-address=172.16.30.3/32,fd6d:b845:4ec3:30::3/128 \
    client-dns=172.16.3.7,fd6d:b845:4ec3::7 client-endpoint=mnemonic.xs4some.nl \
    client-allowed-address=172.16.0.0/22,172.16.30.0/24,172.16.31.0/24,fd6d:b845:4ec3::/48

# ------------------------------------------------------- later: Back To Home
# Only once every device is on wg-home and Tailscale is retired. Not run by this import.
#   /ip cloud set back-to-home-vpn=revoked-and-disabled
#   /interface list member remove [find interface=back-to-home-vpn]
