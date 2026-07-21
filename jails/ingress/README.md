# Ingress (FreeBSD jail draft)

The single front door: one external IPv4 address, one Caddy instance doing SNI/hostname
routing and TLS termination for everything, mirroring the job Traefik + cert-manager
does on the k3s side. Backend jails (`web`, `vaultwarden`, `dns`'s AdGuard Home) only
ever speak plain HTTP internally.

## Why this exists

With a single external IP, multiple HTTPS services can't each bind port 443 directly —
something has to sit in front and dispatch by hostname. Centralizing TLS here (instead
of each backend jail running its own ACME client) means one cert-issuing flow to
reason about, and it's the only thing the router needs to port-forward 80/443 to.

## Components

- **Jail**: `ingress` — runs identically on **both** `midgard` and `asgard`, unlike
  every other jail here which is pinned to one host. It binds the CARP VIP
  (`carp_vip` in `group_vars/all.yaml`), so only whichever host currently holds the VIP
  actually receives traffic — the other copy sits idle until failover.
- **Networking**: needs to be a classic (non-VNET, `ip4=inherit`-style) jail so it can
  bind an address that already lives on the host (the CARP VIP), rather than getting
  its own isolated VNET address like the other jails
- **Reverse proxy / TLS**: Caddy, one `Caddyfile` block per domain, each proxying to a
  backend jail's private IP (`bastille/Bastillefile`)

## Design (resolved)

The README's original worry — a jail binding the CARP VIP — is sidestepped: `ingress`
is a **normal shared-IP jail** on its own address (`ingress_jail_ip`, `172.16.3.11`),
and [`ingress-pf-redirect`](../host-config/ansible/roles/ingress-pf-redirect) sends
`carp_vip:80,443` to it via `pf`, exactly like [`dns-pf-redirect`](../host-config/ansible/roles/dns-pf-redirect)
does for 53/853. No VNET / host-alias-binding jail needed.

- **Caddyfile**: rendered by the `ingress` role from group_vars (backend jail IPs) —
  [`roles/ingress/templates/Caddyfile.j2`](../host-config/ansible/roles/ingress/templates/Caddyfile.j2).
  Caddy preserves the inbound Host header upstream, so the web jail's en/fy routing and
  Vaultwarden's DOMAIN check both work.
- **`mta-sts.xs4some.nl`**: the one hostname with no backend jail at all — Caddy
  answers `/.well-known/mta-sts.txt` directly with a static heredoc `respond` body
  (everything else 404s). No jail owns this content and it's too trivial to justify
  one; adding a static route straight in Caddy is the pattern to follow for any future
  one-off static file like this (don't stuff it into the `web` jail's Hugo site — that
  content is rebuilt from an external git repo and wouldn't survive a rebuild). Gotcha
  hit while writing it: Caddyfile heredoc syntax is `respond <<DELIM` ... `DELIM
  <status>` — the status code goes after the *closing* marker, not the opening one —
  and the delimiter must not appear as a substring anywhere in the body (`STS`
  collided with `STSv1` in the policy text itself and broke parsing silently); use a
  delimiter word unlikely to appear in the content, e.g. `MTASTSPOLICY`.
- **Certs**: Caddy automatic HTTPS (Let's Encrypt HTTP-01 / TLS-ALPN). Requires the
  router to forward WAN 80/443 to `carp_vip` — which is also the public cutover.

## Status

**Live on midgard** (2026-07-19). The router forwards WAN 80/443 to `carp_vip`
(`172.16.3.5`), pf redirects that to the ingress jail (`172.16.3.11`), and Caddy holds
valid Let's Encrypt certs (HTTP-01) for all fronted hosts. Verified end to end over
public HTTPS: `xs4some.nl` + `www.` and `readefries.nl` / `www.` / `de.` → web jail
(en/fy by Host), `vaultwarden.xs4some.nl` → Vaultwarden (UI loads),
`dns.xs4some.nl` root → 404 (admin UI not exposed; only `/dns-query` is routed, and
that route now works — see below), and `mta-sts.xs4some.nl/.well-known/mta-sts.txt` →
200 with the STS policy body, served directly by Caddy (no backend jail; everything
else on that host still 404s).

Vaultwarden data cutover is done (login verified), so the k3s side can be retired once
its remaining routes (static hosts) are re-homed or dropped.

### Still open

- [x] **DoH** (`dns.xs4some.nl`): fixed — AdGuard Home ignores the legacy top-level
  `tls.allow_unencrypted_doh` key on builds past 0.107.0; the key that actually
  matters is `http.doh.insecure_enabled` (was `false`). Set to `true` in
  `dns/files/AdGuardHome.yaml` and redeployed (`--tags bootstrap,dns` — the
  `bootstrap` tag is required too, since that's what syncs `files/` to
  `bastille-templates` before `bastille template` re-applies it). Verified:
  `https://dns.xs4some.nl/dns-query` → 200.
- [ ] Set AdGuard's "behind reverse proxy" trust so DoH client IPs aren't all `ingress`.
- [ ] CARP failover: Caddy on the new master starts cold (certs re-fetched / no shared
  state) — revisit when asgard exists.
- [ ] DoT (853) / plain DNS (53) still bypass this jail — see `dns/README.md`.
- [ ] **IPv6 added, not yet deployed/verified live**: `ingress_jail_ip6` and a
  matching `carp_vip6` alias are wired into the jail-create command, the `carp`
  role, and `ingress-pf-redirect`'s pf rules (validated with `pfctl -n` against the
  full combined ruleset, same approach as the original IPv4 rules). Caddy itself
  needs no config change (it already listens on all addresses inside the jail) —
  this is purely the jail/CARP/pf plumbing to let IPv6 traffic reach it. Needs an
  actual Ansible re-run against midgard plus a public IPv6 HTTPS test before this
  is considered done; also needs the router's IPv6 firewall/forwarding checked (the
  IPv4 forward is WAN 80/443 -> `carp_vip`; the IPv6 side of that hasn't been
  confirmed at all yet since midgard's IPv6 today is only outbound-tested).
