# Web

Bastille jail serving the Hugo static site across several domains — `xs4some.nl` /
`www.xs4some.nl` (English) and `readefries.nl` / `de.readefries.nl` (Frisian). Caddy
serves plain HTTP only; no VIP of its own — the point is so [`ingress`](../ingress)
always has a local copy to reverse-proxy to no matter which host currently holds its
CARP VIP. TLS terminates once, centrally, at `ingress`.

## Components

- **Jail**: `web`, FreeBSD `{{ freebsd_release }}` thin jail (IP `172.16.3.8`)
- **Server**: Caddy, plain HTTP only (`bastille/Bastillefile`) — no ACME here, see
  [`ingress/`](../ingress) for where the cert actually gets issued. The Caddyfile
  ports the Host-based language routing from the source repo's `nginx.conf`:
  `(de.)readefries.nl` → the Frisian `/fy/` build, every other host → the English root.
- **Content**: Hugo site built from `https://codeberg.org/readefries/web` (bilingual
  en + fy, theme `hugo-theme-m10c` pulled in as a git submodule; needs hugo-extended
  for the theme's SCSS). Built in-jail with `hugo --gc --minify`, same as the repo's
  own `.forgejo` CI. `resources/` and `public/` are gitignored upstream, so SCSS is
  compiled at build time — the theme submodule must be checked out.

### Content updates

The site content is pulled from the latest `readefries-web` generic package on
Codeberg. The `web` Ansible role installs `/usr/local/sbin/update-web-site.sh` on
each host, runs it during deploy, and schedules a daily root cron job at 04:20 that
refreshes the jail from the newest published tarball and logs to
`/var/log/web-update.log` on the host.

## Status

**Deployed and serving on mnemonic** (2026-07-19) at `172.16.3.8:80`. Verified the
Host-based language routing end to end: `xs4some.nl` / `www.xs4some.nl` →
`<html lang=en-us>`, `readefries.nl` / `de.readefries.nl` → `<html lang=fy>`,
`www.readefries.nl` → en-us (faithful to the source `nginx.conf` regex, which excludes
`www.`), shared assets not language-rewritten, `/healthz` → `ok`. Rebuilt cleanly from
a destroyed jail via Ansible, so the whole chain (create → template → hugo build) is
reproducible. Fronted by `ingress`, permanently single-host now (briefly ran on
asgard too, decommissioned 2026-09).

Config knobs: `web_jail_ip` — per-host in `../host-config/ansible/host_vars/`
(`172.16.3.8` on mnemonic; asgard's `172.16.2.8` counterpart is gone with its
decommission — see the addressing table in `../README.md`) — plus `web_site_git_repo`
and `web_site_git_tag`
(the git ref — branch, tag, or commit — to build; `main` by default) in
`../host-config/ansible/group_vars/all/vars.yaml`.

Still open:

- [ ] Point `ingress`'s Caddyfile at `172.16.3.8:80` once `ingress` is built, and
  confirm ingress forwards the Host header (the language routing depends on it).

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit web_hosts --tags bootstrap,web
```

To force a refresh outside the daily schedule, re-run the same command or execute
`/usr/local/sbin/update-web-site.sh` on the host.
