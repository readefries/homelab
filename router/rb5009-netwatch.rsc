# Out-of-band alerting: the router watches the edge VPS and AdGuard and pushes to ntfy
# when they go down or come back. Everything else that alerts (check-*.sh, Grafana) runs
# ON the edge, so a dead edge (VPS outage, a broken wg-edge tunnel, Caddy down) is exactly
# the case nothing else reports.
#
# Run once (add lines aren't idempotent; to re-run, first:
#   /tool netwatch remove [find name~"^(edge-host|dns|edge-ingress|mnemonic-host|mnemonic-ingress)\$"] ):
#   1. Replace <NTFY_TOPIC> below with the topic from the vault (ntfy_topic in
#      jails/host-config/ansible/group_vars/all/vault.yaml — same topic the jail
#      alerts use). Don't commit the filled-in copy.
#   2. /import file=rb5009-netwatch.rsc verbose=yes
#
# Checks (from the router's side):
#   - icmp     172.16.31.1      the edge VPS (its wg-edge address): VPS up AND the tunnel works
#   - tcp-conn 172.16.3.7:53    DNS itself (the adguard container on this router)
#   - tcp-conn 10.20.0.11:443   the edge's ingress (Caddy), over wg-edge
# Three separate entries rather than one, so the alert says WHAT is down: a crashed
# AdGuard or Caddy fires only its own; the edge dying fires host + ingress.
#
# mnemonic used to be watched here (icmp 172.16.0.8, ingress on the CARP VIP 172.16.3.5).
# Both entries were replaced 2026-12-02 when its last service moved to the edge; add a
# plain icmp entry for 172.16.0.8 again if it ever serves something.
#
# The router's own resolver is 9.9.9.9 (/ip dns print, checked 2026-11-12), not AdGuard,
# so /tool fetch can still resolve ntfy.sh while AdGuard is down. Keep it that way: never
# point /ip dns servers at 172.16.3.x.
#
# Test with /tool netwatch print detail, then stop AdGuard for a minute
# (/container stop adguard — mind the ssh alias, see router/README.md) or, for the edge
# entries, block 10.20.0.11 briefly.
#
# Header fields are comma-separated in /tool fetch, so keep commas out of titles.

# One { } block on purpose: /import runs each top-level command in its own scope, so a
# bare `:local topic` on its own line is gone by the time the `add` lines run, and the
# alerts silently post to https://ntfy.sh/ (400 Bad Request). Found the hard way.
{
:local topic "<NTFY_TOPIC>"

/tool netwatch add name=edge-host type=icmp host=172.16.31.1 interval=30s startup-delay=5m \
    comment="edge VPS reachable over wg-edge" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: edge VPS DOWN (router netwatch),Priority: urgent,Tags: rotating_light\" \
        http-data=\"The edge VPS (172.16.31.1 on wg-edge) stopped answering ping. Every service that moved off the house is down with it, or the tunnel is.\" } on-error={ :log warning \"netwatch: ntfy send failed (edge-host down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: edge VPS back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"The edge VPS (172.16.31.1) answers ping again.\" } on-error={ :log warning \"netwatch: ntfy send failed (edge-host up)\" }")

/tool netwatch add name=dns type=tcp-conn host=172.16.3.7 port=53 interval=1m startup-delay=5m \
    comment="DNS (adguard container on this router)" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: DNS DOWN (router netwatch),Priority: high,Tags: warning\" \
        http-data=\"172.16.3.7:53 not accepting connections - AdGuard down.\" } on-error={ :log warning \"netwatch: ntfy send failed (dns down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: DNS back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"172.16.3.7:53 accepting connections again.\" } on-error={ :log warning \"netwatch: ntfy send failed (dns up)\" }")

/tool netwatch add name=edge-ingress type=tcp-conn host=10.20.0.11 port=443 interval=1m startup-delay=5m \
    comment="ingress (Caddy) on the edge VPS, over wg-edge" \
    down-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: ingress DOWN (router netwatch),Priority: high,Tags: warning\" \
        http-data=\"10.20.0.11:443 not accepting connections - the edge ingress jail / Caddy is down. Vaultwarden, Immich, Grafana and the other sites are unreachable.\" } on-error={ :log warning \"netwatch: ntfy send failed (edge-ingress down)\" }") \
    up-script=(":do { /tool fetch url=\"https://ntfy.sh/$topic\" http-method=post output=none \
        http-header-field=\"Title: ingress back up,Priority: default,Tags: white_check_mark\" \
        http-data=\"10.20.0.11:443 accepting connections again.\" } on-error={ :log warning \"netwatch: ntfy send failed (edge-ingress up)\" }")
}
