# Out-of-band alerting: the router watches mnemonic and pushes to ntfy when it goes
# down or comes back. Everything else that alerts (check-*.sh, Grafana) runs ON
# mnemonic, so a dead mnemonic — power, kernel panic, a NIC driver that didn't come
# back after a reboot — is exactly the case nothing else reports.
#
# Run once (add lines aren't idempotent; to re-run, first:
#   /tool netwatch remove [find name~"^(mnemonic-host|dns|mnemonic-ingress)\$"] ):
#   1. Replace <NTFY_TOPIC> below with the topic from the vault (ntfy_topic in
#      jails/host-config/ansible/group_vars/all/vault.yaml — same topic the jail
#      alerts use). Don't commit the filled-in copy.
#   2. /import file=rb5009-netwatch.rsc verbose=yes
#
# Checks (from the router's LAN side):
#   - icmp     172.16.0.8       the host itself is up
#   - tcp-conn 172.16.3.7:53    DNS itself (the dns jail now, the adguard container
#                               on this router after the cutover)
#   - tcp-conn 172.16.3.5:443   ingress (Caddy) via the CARP VIP
# Three separate entries rather than one, so the alert says WHAT is down: a crashed
# AdGuard or Caddy fires only its own; mnemonic dying fires host + ingress (and DNS
# too, until DNS moves to the router's adguard container).
#
# The router's own resolver is 9.9.9.9 (/ip dns print, checked 2026-11-12), not the
# dns jail, so /tool fetch can still resolve ntfy.sh while mnemonic is down. Keep it
# that way: never point /ip dns servers at 172.16.3.x.
#
# Test with /tool netwatch print detail, then stop AdGuard for a minute (in the dns
# jail: service adguardhome stop; after the move: /container stop adguard).
#
# Header fields are comma-separated in /tool fetch, so keep commas out of titles.

# One { } block on purpose: /import runs each top-level command in its own scope, so a
# bare `:local topic` on its own line is gone by the time the `add` lines run, and the
# alerts silently post to https://ntfy.sh/ (400 Bad Request). Found the hard way.
{
:local topic "<NTFY_TOPIC>"

/tool netwatch add name=mnemonic-host type=icmp host=172.16.0.8 interval=30s startup-delay=5m \
    comment="mnemonic host reachable" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: mnemonic DOWN (router netwatch),Priority: urgent,Tags: rotating_light\" \
        http-data=\"mnemonic (172.16.0.8) stopped answering ping. All jails are down with it.\" } on-error={ :log warning \"netwatch: ntfy send failed (mnemonic-host down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: mnemonic back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"mnemonic (172.16.0.8) answers ping again.\" } on-error={ :log warning \"netwatch: ntfy send failed (mnemonic-host up)\" }")

/tool netwatch add name=dns type=tcp-conn host=172.16.3.7 port=53 interval=1m startup-delay=5m \
    comment="DNS (adguard container on this router)" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: DNS DOWN (router netwatch),Priority: high,Tags: warning\" \
        http-data=\"172.16.3.7:53 not accepting connections - AdGuard down.\" } on-error={ :log warning \"netwatch: ntfy send failed (dns down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: DNS back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"172.16.3.7:53 accepting connections again.\" } on-error={ :log warning \"netwatch: ntfy send failed (dns up)\" }")

/tool netwatch add name=mnemonic-ingress type=tcp-conn host=172.16.3.5 port=443 interval=1m startup-delay=5m \
    comment="ingress (Caddy) on the CARP VIP" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: ingress DOWN (router netwatch),Priority: high,Tags: warning\" \
        http-data=\"172.16.3.5:443 not accepting connections - ingress jail / Caddy down.\" } on-error={ :log warning \"netwatch: ntfy send failed (mnemonic-ingress down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: ingress back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"172.16.3.5:443 accepting connections again.\" } on-error={ :log warning \"netwatch: ntfy send failed (mnemonic-ingress up)\" }")
}
