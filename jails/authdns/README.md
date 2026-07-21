# Authoritative DNS / hidden master (FreeBSD jail draft)

New role, no existing k3s equivalent — the k3s side only ever ran recursive/filtering
DNS ([`dns/`](../dns)), never an authoritative server. This jail runs **NSD**
(NLnet Labs' authoritative-only nameserver — no recursion in the same process) as a
**hidden master**: it holds the real zone data for `xs4some.nl` and friends, but is
never queried directly by resolvers or the public internet. The only thing that talks
to it is the anycast secondary DNS service already subscribed to (currently hosting
the zones), which pulls updates via AXFR/IXFR and is the only nameserver actually
published in the domain's NS records.

## Components

- **Jail**: `authdns`, FreeBSD `{{ freebsd_release }}` thin jail on both `midgard` and
  `asgard` — but **not identically**. `authdns_primary_host` (midgard) gets
  `bastille-primary/Bastillefile`; the other host gets `bastille-secondary/Bastillefile`
- **Authoritative server**: NSD, in a primary/secondary split between the two hosts
  themselves (see "Day-to-day zone edits" below) — deliberately not "Ansible pushes
  identical zone files to both," since that would mean going through a full playbook
  run for every DNS record change
- **Failover**: its own dedicated CARP VIP (`authdns_carp_vip`/`carp1`), separate from
  the `carp_vip`/`carp0` that `ingress`/`dns` share, so its AXFR/NOTIFY listener on
  port 53 never collides with the recursive resolver's port 53 on `carp_vip`. The
  external anycast secondary always targets `authdns_carp_vip`, unaware of which
  internal host is currently answering behind it
- **Public exposure**: this is the *only* jail in `jails/` whose port 53 should be
  forwarded from the router's single public IPv4 — TCP+UDP 53 → `authdns_carp_vip`,
  nothing else. The recursive resolver's port 53 on `carp_vip` stays LAN-only and
  un-forwarded on purpose (an internet-facing recursive resolver is a DNS-amplification
  abuse vector); roaming access to that one goes through DoH-via-`ingress` or WireGuard
  instead, never by exposing `carp_vip`'s port 53
- **Config source of truth**: none in this repo yet — the zone data currently lives in
  the secondary provider's UI/API, not as files here. Export it from there as a
  starting point rather than hand-authoring zones from scratch.

## Day-to-day zone edits

Ansible provisions this role once (jail, NSD, TSIG, pf, CARP) and is **not** the
ongoing editing mechanism — re-running a playbook for every DNS record change would
be painful. Instead:

1. SSH into whichever host is `authdns_primary_host` (midgard) and edit the zonefile
   directly, in the jail's own `/usr/local/etc/nsd/zones/`.
2. Bump the SOA serial (required — secondaries only notice a change via serial
   comparison) and run `service nsd reload` inside the jail (`bastille cmd authdns
   service nsd reload`) — NOT `nsd-control reload`: `nsd-control` needs its own TLS
   cert setup that we deliberately skipped (`control-enable: no` in nsd.conf).
3. NSD's own `notify` config sends NOTIFY to both the secondary host (asgard) and the
   external anycast provider; both pull the update via AXFR/IXFR automatically. No
   Ansible run, no touching `asgard` directly.

**Important**: `jails/authdns/files/zones/xs4some.nl.zone` in this repo is only a
_bootstrap_ snapshot, not kept in sync with live hand-edits. Re-running
`ansible-playbook --tags authdns` (or `--tags authdns,bootstrap`) will silently `CP`
that git-tracked file back over any live edits made directly on the jail, wiping them
out. If you ever need to redeploy this role after making live edits, back-port those
edits into the git-tracked zonefile first — otherwise the redeploy will regress the
zone to whatever's last committed.

Plain zonefile editing is fine for now — a friendlier editing path (script to
auto-bump the serial, or swapping the primary side for something with a real
CLI/API) is worth revisiting later, not a blocker today.

## Status

Not deployed. Needs:

- [ ] Confirm the `bastille template` directive syntax used in both
  `bastille-primary/Bastillefile` and `bastille-secondary/Bastillefile`
- [ ] Confirm `nsd` is current in FreeBSD `pkg`
- [x] Export the current zone data from the secondary provider (standard RFC 1035
  zonefile format) and commit it as the actual primary-side zonefile — done:
  `files/zones/xs4some.nl.zone`, exported from ClouDNS. Not yet wired into the
  primary Bastillefile's `CP` directive or `bastille-install`'s per-jail files sync.
- [x] Get the external secondary provider's AXFR source IP(s) and generate a TSIG
  key — fill in `authdns_secondary_ips` / `authdns_tsig_key` in
  `../host-config/ansible/group_vars/all.yaml` — done: real ClouDNS IPv4 sources,
  a real TSIG key (generated via `openssl rand -base64 32`), and a real jail IP are
  all set. IPv6 sources also captured (see the IPv6 item below).
- [ ] Author the actual `nsd.conf` for each side: primary needs `provide-xfr`/`notify`
  to both asgard's internal address and `authdns_secondary_ips`; secondary needs
  `request-xfr`/`allow-notify` from midgard's internal address
- [ ] Confirm the `pf` `rdr`/`pass` syntax in `authdns-pf-redirect` against a real
  ruleset — still untested against real traffic, but the logic and syntax are now
  validated with `pfctl -n` (dummy IPs) against the actual combined `/etc/pf.conf`
  shape (ingress + dns + authdns blocks, in real apply order). Fixed a real bug found
  in review: the per-IP rules used to be `rdr pass` with the catch-all `block` right
  after — since that `block` matches every source (not just unlisted ones), without
  something stopping evaluation at the allowed IPs first it would win last-match-wins
  and silently block the allowed secondary IPs too. `quick` isn't valid on the legacy
  `rdr` grammar at all (confirmed against pfctl's BNF), and FreeBSD pf requires
  translation rules and filtering rules to stay in separate groups (translation
  first) — so the fix splits it: plain `rdr` (translation, no `pass`) per allowed IP,
  then `pass in quick` per allowed IP, then `block in quick` as the catch-all.
- [ ] Confirm midgard/asgard can already reach each other directly for the internal
  AXFR exchange (LAN, not through `pf`/CARP at all) — no rule drafted for this yet
  since it's host-to-host, not internet-facing
- [ ] Reconfigure the external secondary provider to pull from `authdns_carp_vip`
  instead of wherever the zone is edited today, and remove write access there once
  cutover is confirmed
- [ ] Assign a real jail IP in `../host-config/ansible/group_vars/all.yaml` — same IP
  on both hosts is fine, jail addressing is host-local (see `dns_jail_ip` comment)
  — done: `authdns_jail_ip: "172.16.3.12"`.
- [ ] **IPv6 added, not yet deployed/verified live**: `authdns_jail_ip6`, a matching
  `authdns_carp_vip6` alias, and `authdns_secondary_ips6` (ClouDNS's real IPv6
  AXFR/NOTIFY sources — their own `2a01:4f8::/32` range, unrelated to our
  `2a02:a457:f2c0::/48`) are wired into the jail-create command, the `carp` role,
  and `authdns-pf-redirect`'s pf rules (validated with `pfctl -n` against the full
  combined ruleset — v4 and v6 `rdr`/`pass`/`block` groups kept in the same
  category order as the existing IPv4-only fix). `nsd.conf` itself doesn't exist
  yet (see the item above), so once it's authored it needs `interface:`/`ip-address:`
  entries for both `authdns_jail_ip` and `authdns_jail_ip6`, and `provide-xfr`/
  `notify` entries for `authdns_secondary_ips6` alongside the v4 ones.

## Deploy (once the above is resolved)

```bash
ansible-playbook -i ../host-config/ansible/inventory ../host-config/ansible/site.yaml --limit authdns_hosts
```
