# Authoritative DNS (FreeBSD jail)

New role, no existing k3s equivalent — the k3s side only ever ran recursive/filtering
DNS ([`dns/`](../dns)), never an authoritative server. This jail runs **NSD**
(NLnet Labs' authoritative-only nameserver — no recursion in the same process) and
holds the real zone data for every zone in `authdns_zones`
(`../host-config/ansible/group_vars/all/vars.yaml`).

**Two different exposure models coexist, per zone**, because each zone's secondary
provider has different requirements:

- **Hidden master** (`xs4some.nl`, via ClouDNS): NSD here is never queried directly by
  resolvers or the public internet. Only ClouDNS's own AXFR-source IPs may reach port
  53 at all, and ClouDNS alone is the nameserver actually published in the domain's NS
  records.
- **Public secondary-of-mine** (`readefries.nl`, via TransIP): TransIP's own "use your
  own nameservers, with ours as secondary" model requires *our* NS to be listed first
  in the public NS records — meaning ordinary resolvers query it directly, not just
  TransIP's AXFR puller. This is why `authdns-pf-redirect` now opens port 53 to
  everyone (with pf/NSD rate-limiting as defense-in-depth) rather than allow-listing
  only known secondary IPs — see that role's own comments for the exact mechanics.

Onboarding a new zone this way, in order: **add DNSSEC keys and signing first** (so
the zone is never transferred to a secondary provider unsigned only to be re-signed
later — see "Adding a new zone" below), *then* wire up the secondary provider,
*then* flip the registrar's NS delegation over.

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
- **Public exposure**: `authdns-pf-redirect` forwards port 53 (UDP+TCP, both
  IPv4/IPv6) from the router to `authdns_carp_vip`/`authdns_carp_vip6` for *any*
  source, with pf connection-rate limiting as defense-in-depth (an `<authdns_abusers>`
  overload table auto-blocks sources exceeding `max-src-conn-rate`). This is a
  deliberate change from the original allow-list-only design: once any zone in
  `authdns_zones` gets real public NS records (`readefries.nl` does), ordinary
  resolvers query this jail directly, the same as any other authoritative server, so
  pf can no longer gate "who's allowed to query at all" by known-secondary-IP. AXFR/
  NOTIFY (actual zone transfers) stay properly restricted regardless — that ACL lives
  entirely in `nsd.conf.j2`'s per-zone `provide-xfr`/`allow-notify`/`request-xfr`
  entries, scoped to `authdns_secondary_ips`/`authdns_secondary_ips6` plus the
  internal midgard/asgard peer. Note this means `xs4some.nl` (still hidden-master via
  ClouDNS, no public NS record anywhere) is *technically* reachable by any source too,
  now that the two zones share one pf-forwarded VIP — its "hidden" status currently
  rests entirely on not being listed as anyone's NS, not on pf blocking non-ClouDNS
  traffic. Worth revisiting (a second, stricter VIP for true-hidden zones only) if
  more hidden-master zones get added alongside public ones later.
- **DNSSEC**: signed zones (`authdns_zones[].dnssec: true`) get a real KSK/ZSK pair
  (ECDSAP256SHA256 / algorithm 13), generated once via `ldns-keygen` on the primary
  jail and never regenerated for a live zone (doing so invalidates the previously
  published DS record and breaks validation until the registrar's DS is updated).
  Public DNSKEY basenames/material live in `vars.yaml` per zone; private key material
  lives vault-encrypted in `vault.yaml`'s `authdns_dnssec_private_keys`, restored to
  the jail by `roles/authdns/tasks/dnssec-zone.yaml`. **Sign before transferring**:
  a zone should be fully DNSSEC-signed and verified on the primary *before* a
  secondary provider (or a public NS delegation) ever sees it — re-signing later
  means every secondary has to re-pull, and an unsigned interim window is exactly
  when things go unnoticed.
- **RRL (Response Rate Limiting)**: NSD's own protocol-aware defense against being
  abused as a DNS-amplification reflector (`rrl-*` settings in `nsd.conf.j2`'s
  `server:` block) — the primary defense once a zone's NS is public, since pf itself
  can no longer gate by known-secondary-IP for those zones.
- **Config source of truth**: `../host-config/ansible/group_vars/all/vars.yaml`'s
  `authdns_zones` list is authoritative for which zones exist, their DNSSEC status,
  and their key basenames — `nsd.conf.j2` and the Bastillefiles are generated/wired
  from it (mostly; see the Bastillefile caveat below).

## Day-to-day zone edits

Ansible provisions this role once (jail, NSD, TSIG, pf, CARP) and is **not** the
ongoing editing mechanism — re-running a playbook for every DNS record change would
be painful. Instead:

1. SSH into whichever host is `authdns_primary_host` (midgard) and edit the zonefile
   directly, in the jail's own `/usr/local/etc/nsd/zones/`.
2. Bump the SOA serial (required — secondaries only notice a change via serial
   comparison) and, **for DNSSEC-signed zones**, re-run `ldns-signzone` with the
   zone's existing KSK/ZSK (never generate new keys for a live zone — see the DNSSEC
   bullet above) to produce a fresh `<zone>.zone.signed` before reloading.
3. Run `service nsd reload` inside the jail (`bastille cmd authdns service nsd
   reload`) — NOT `nsd-control reload`: `nsd-control` needs its own TLS cert setup
   that we deliberately skipped (`control-enable: no` in nsd.conf).
4. NSD's own `notify` config sends NOTIFY to the secondary host (asgard) and to any
   secondary provider that supports it (ClouDNS does). **TransIP does not support
   NOTIFY** — it polls the primary's SOA serial on its own refresh interval (per the
   zone's SOA `refresh` field), so a `readefries.nl` edit may take up to that long to
   propagate to TransIP even though asgard/ClouDNS-style secondaries see it
   immediately.

**Important**: `jails/authdns/files/zones/*.zone` in this repo are only _bootstrap_
snapshots, not kept in sync with live hand-edits (per-user convention: hand-edit live
on the primary jail is the source of truth for day-to-day changes; only back-port an
edit into git once it's been verified working live, not immediately after editing).
Re-running `ansible-playbook --tags authdns` will silently `CP` the git-tracked files
back over any live edits made directly on the jail, wiping them out — this now
applies per-zone (`Bastillefile` needs a `CP` line added for each new zone in
`authdns_zones`, since Bastillefiles are static and not templated). If you ever need
to redeploy this role after making live edits, back-port those edits into the
git-tracked zonefile first — otherwise the redeploy will regress the zone to
whatever's last committed.

Plain zonefile editing by hand is still fine for occasional/manual changes. For
anything CI/CD-driven (or to avoid the fiddly manual steps below), see
"Automated add/update scripts" instead.

## Automated add/update scripts

`scripts/add-zone.sh` and `scripts/update-zone.sh` automate the two runbooks
below end-to-end — onboarding a brand-new zone, or bumping+redeploying+
re-signing an existing one — including DNSSEC key generation/vault-encryption,
so this can be run from a CI/CD task instead of by hand. Both are thin bash
wrappers around `scripts/authdns-zone-tool` (a small Go CLI that does the
actual vars.yaml/vault.yaml/Bastillefile/zonefile text surgery — chosen over a
YAML library because `vault.yaml` has hand-formatted `!vault` scalars that
don't round-trip through a full YAML load/dump).

```bash
# Onboard a brand-new zone (TransIP delegation pattern, DNSSEC-signed by default)
scripts/add-zone.sh <zone> --zonefile /path/to/prepared-zonefile.zone

# Apply a day-to-day edit to an existing zone (bump serial, redeploy, re-sign, reload)
scripts/update-zone.sh <zone> [--zonefile /path/to/updated-zonefile.zone]
```

Both scripts SSH into `authdns_primary_host` (looked up dynamically, never
hardcoded) for `ldns-keygen`/`ldns-signzone`/`service nsd reload|restart`, and
run `ansible-vault encrypt_string` / `ansible-playbook --tags authdns` locally
(picking up `vault_password_file` from `ansible.cfg` automatically). Run
`--help`-style usage by invoking either script with no arguments, or read the
comment header at the top of each file for the full flag list. Requires `go`,
`ssh`, `ansible-playbook`, `ansible-vault`, and `jq` on whatever host/runner
invokes them.

`add-zone.sh` still follows the same "sign before transferring" rule as the
manual steps below (see "Adding a new zone") — it signs and restarts NSD as
part of onboarding, but does **not** touch the registrar or configure a
secondary provider; that's still a manual step once the zone is verified live,
and the script prints the DS record as a reminder.

## Custom NSD build

The ISP terminating this jail's public-facing port 53 requires that queries for
zones we're not authoritative for be silently dropped instead of answered with
REFUSED. Stock NSD doesn't have that option, so this jail runs a patched build —
end to end, that's three pieces:

1. **Build & publish**: `.forgejo/workflows/build-nsd-package.yaml` (repo root)
   polls `NLnetLabs/nsd`'s own releases (never master — this only ever patches an
   actual tagged release), applies the fix as a fixed commit
   (`readefries/nsd@91ef00a`) rather than tracking a moving branch — so a future
   upstream release touching the same lines fails the build loudly instead of
   silently drifting — and builds a real FreeBSD package on the
   `codeberg-runner-bsd` runner (`../codeberg-runner/README.md`). Published to
   Codeberg's own generic package registry (`nsd-freebsd`, owner `readefries`,
   public read — no auth needed to download) rather than standing up a dedicated
   pkg repo for one package. Runs on a schedule; there's no "latest" alias on
   Forgejo's package API, so consumers list published versions and take the
   newest by `created_at`.

2. **Provisioning** (`bastille-primary/Bastillefile` and `bastille-secondary/
   Bastillefile`): plain `PKG nsd`, stock and unpatched. Deliberately nothing
   NSD-version-specific here — see the next point for why.

3. **Keeping it current** (`roles/authdns/files/check-nsd-update.sh`, deployed by
   the `authdns` role): a host-level script, run once right after every single
   `--tags authdns` invocation (not just first deploy — a zone edit via
   add-zone.sh/update-zone.sh re-verifies this every time too, at essentially no
   cost since the script no-ops once already current) *and* nightly from root's
   crontab on both hosts, that checks Codeberg for a
   newer published version than what's recorded in the jail's own
   `/usr/local/etc/nsd/.nsd-freebsd-version` marker, and if there is one, extracts
   the package's binaries directly (deliberately not `pkg add` — that would
   register a second package claiming ownership of files the stock `nsd` package
   already owns, leaving `pkg`'s own database inconsistent about which package a
   later `pkg upgrade`/`pkg check` should trust) over the ones `PKG nsd` installed,
   then restarts NSD. This is *why* step 2 above needs no NSD-specific logic at
   all: whether the jail was created five minutes ago or five months ago, this is
   the one thing that ever changes its NSD build — no separate "just provisioned"
   code path to keep in sync with the steady-state one.

   Ansible only ever runs from a laptop, not continuously on these hosts, so this
   couldn't be an Ansible-side check — the cron job is the actual mechanism, not
   wallpaper alongside a "real" Ansible-driven update path. The two hosts'
   cron times are staggered 30 minutes apart (`:15`/`:45` past 3am, keyed off
   `authdns_primary_host`) rather than simultaneous: this pair exists specifically
   for failover resilience, and `service nsd restart` briefly stops that host
   answering queries (CARP failover is host/interface liveness, not NSD-process
   health, so a restart alone never triggers a failover) — a same-instant restart
   on both hosts would mean neither answers for that window.

   **Ordering guarantee**: in `authdns/tasks/main.yaml`, this check runs *before*
   the "Ensure NSD is running"/"Start NSD if not running" tasks, not after. That's
   deliberate, not incidental — the whole point of this patch is the ISP's abuse
   team's REFUSED-vs-drop requirement, so NSD must never be observed running
   unpatched here, not even for the seconds it'd take Ansible to reach a
   patch-after-start task. Running the check first means the very first time NSD
   ever starts on a given jail (fresh create, or a from-scratch rebuild), it's
   already the patched build — `service nsd restart` inside the script is what
   starts it, since nothing is running yet to stop first.

Configure flags (baked into the CI build, not something this jail's Bastillefile
needs to know about) mirror FreeBSD's `dns/nsd` port `OPTIONS_DEFAULT` (minus
`DNSTAP`/`MUNIN_PLUGIN`, which pull in dependencies the build doesn't otherwise
need) — in particular `--enable-ratelimit`, since `nsd.conf.j2`'s `rrl-*` options
would make NSD refuse to start without it.

## Adding a new zone (manual)

1. Add SOA + NS records (and a sane `$TTL`, e.g. `300` — several exported zonefiles
   have shown up with `$TTL 1`, which is a footgun, not a real value) to
   `jails/authdns/files/zones/<zone>.zone`.
2. **If it'll be DNSSEC-signed** (recommended, and required before handing the zone
   to a new secondary/registrar): generate a KSK+ZSK pair on the primary jail via
   `ldns-keygen` (ECDSAP256SHA256 / algorithm 13, matching existing zones), add the
   public key basenames/material to a new entry in `authdns_zones` (`vars.yaml`), and
   the private key material to `authdns_dnssec_private_keys` in `vault.yaml`
   (vault-encrypted). Never reuse another zone's keys — DNSSEC keys are strictly
   per-zone-apex.
3. Add a `CP files/zones/<zone>.zone ...` line to `bastille-primary/Bastillefile`
   (Bastillefiles aren't templated, this is manual per zone).
4. Add the new entry to `authdns_zones` in `vars.yaml` (name, `dnssec` flag, key
   basenames) — `nsd.conf.j2` picks it up automatically from there, no template
   changes needed for a new zone itself.
5. Sign the zone on the primary (`ldns-signzone`) if DNSSEC, verify it resolves
   correctly directly against the jail/CARP VIP, *then* configure the secondary
   provider and only then flip the registrar's NS delegation and publish the DS
   record — never the other way around.

## Status

Not deployed. Needs:

- [x] Confirm the `bastille template` directive syntax used in both
  `bastille-primary/Bastillefile` and `bastille-secondary/Bastillefile`
- [x] Confirm `nsd` is current in FreeBSD `pkg`
- [x] Zone data: `xs4some.nl` (exported from ClouDNS) and `readefries.nl` (exported
  from the previous provider, SOA/NS/DNSSEC added here) both live in
  `files/zones/*.zone` and are wired into `bastille-primary/Bastillefile`'s `CP`
  directives.
- [x] Secondary provider AXFR source IPs + TSIG: `authdns_secondary_ips`/
  `authdns_secondary_ips6` (ClouDNS + TransIP ranges) and a real TSIG key are set in
  `vars.yaml`. Note TransIP doesn't use TSIG the same way ClouDNS does — its AXFR
  pull is IP-restricted only; the shared TSIG key still applies to the internal
  midgard/asgard peer relationship.
- [x] `nsd.conf.j2` authored, looping over `authdns_zones` for both the primary and
  secondary sides — `provide-xfr`/`notify` to `authdns_secondary_ips`/6 and the
  internal peer on the primary; `request-xfr`/`allow-notify` from the primary on the
  secondary. RRL settings added to the `server:` block.
- [x] DNSSEC: per-zone KSK/ZSK generation, vault storage, and jail-restore
  (`roles/authdns/tasks/dnssec-zone.yaml`) wired in and verified (`--list-tasks`,
  vault round-trip check). `readefries.nl`'s keys generated; DS record captured for
  later registrar publishing (**not yet published** — do this only after the zone is
  verified live).
- [x] `authdns-pf-redirect`: rewritten from allow-list-only to public-with-rate-
  limiting (`rdr` + `<authdns_abusers>` overload table + `pass`/`block` groups),
  since `readefries.nl` needs ordinary resolvers to reach this jail directly. Syntax
  verified with `pfctl -n -f` against the real, currently-deployed combined pf.conf
  on midgard (ingress + dns + authdns blocks, in real apply order) — dry-run only,
  not yet applied live.
- [ ] Confirm midgard/asgard can already reach each other directly for the internal
  AXFR exchange (LAN, not through `pf`/CARP at all) — no rule drafted for this yet
  since it's host-to-host, not internet-facing
- [ ] Run the playbook (`--limit authdns_hosts`) to actually push the new
  `nsd.conf`, zone `CP`s, DNSSEC key restore, and pf changes to the live jails
- [ ] Sign `readefries.nl` live on the primary jail (`ldns-signzone`) and confirm it
  resolves correctly directly against the jail/CARP VIP before touching the
  registrar side at all
- [ ] Registrar-side cutover for `readefries.nl` at TransIP (own NS listed first,
  `ns0.transip.net` as secondary per their KB workflow), confirm whether any glue
  record is needed (`ns.xs4some.nl` is out-of-bailiwick for `readefries.nl`, so
  likely not), and only then publish the DS record there
- [x] Assign a real jail IP: `authdns_jail_ip` / `authdns_jail_ip6`, per-host in
  `../host-config/ansible/host_vars/` (`172.16.3.12` on midgard, `172.16.2.12` on
  asgard). The secondary's AXFR peer address is derived from the primary's
  `authdns_jail_ip` via `hostvars` — previously `ansible_host`, which is the host,
  not the jail, and resolved to empty so every zone block was silently omitted.
- [x] IPv4 + IPv6 both wired through jail-create, `carp`, `authdns-pf-redirect`, and
  `nsd.conf.j2` — verified end-to-end for both `xs4some.nl` (hidden-master) and
  `readefries.nl` (public) shapes.
- [ ] Revisit later: whether `xs4some.nl` should also get a real `NS` record (not
  just the `ns` glue-style A/AAAA record already added) pointing at `ns.xs4some.nl`,
  making it a second public zone alongside `readefries.nl` — deliberately deferred
  until `readefries.nl` is proven out first.
- [ ] Onboard the other pending zone exports (`frieschestaartklok.com`,
  `friesestaartklok.com`, `klokreparatiejoure.nl`) — each needs SOA/NS records added
  the same way `readefries.nl` did, still out of scope for now.

## Deploy (once the above is resolved)

```bash
ansible-playbook -i ../host-config/ansible/inventory ../host-config/ansible/site.yaml --limit authdns_hosts
```
