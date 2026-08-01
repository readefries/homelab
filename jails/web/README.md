# Web (FreeBSD jail draft)

Mirror of [`www/`](../../www), running as a Bastille jail. Single static site that
answers to several domains — `xs4some.nl` / `www.xs4some.nl` (English) and
`readefries.nl` / `de.readefries.nl` (Frisian). Deliberately simpler than the k3s
version: no container image / registry, no multi-replica Deployment — just Caddy
serving a Hugo build. No VIP of its own; the point is purely so [`ingress`](../ingress)
always has a local copy to reverse-proxy to no matter which host currently holds its
CARP VIP. The jail only ever serves plain HTTP — TLS terminates once, centrally, at
`ingress`.

## Components

- **Jail**: `web`, FreeBSD `{{ freebsd_release }}` thin jail (IP `172.16.3.8`)
- **Server**: Caddy, plain HTTP only (`bastille/Bastillefile`) — no ACME here, see
  [`ingress/`](../ingress) for where the cert actually gets issued. The Caddyfile
  ports the Host-based language routing from the source repo's `nginx.conf`:
  `(de.)readefries.nl` → the Frisian `/fy/` build, every other host → the English root.
- **Content**: Hugo site built from `https://codeberg.org/readefries/xs4some` (bilingual
  en + fy, theme `hugo-theme-m10c` pulled in as a git submodule; needs hugo-extended
  for the theme's SCSS). Built in-jail with `hugo --gc --minify`, same as the repo's
  own `.forgejo` CI. `resources/` and `public/` are gitignored upstream, so SCSS is
  compiled at build time — the theme submodule must be checked out.

### Content updates — DEFERRED

The **automated** update path is intentionally left for later, once the Forgejo
runner jails exist on the FreeBSD side (they don't yet). At that point CI will build
and push to the web jail on each commit. **For now** the site is built once at deploy
time by the `web` Ansible role (clone + submodule + `hugo`), and the interim "update"
is just re-running that role.

## Status

**Deployed and serving on midgard** (2026-07-19) at `172.16.3.8:80`. Verified the
Host-based language routing end to end: `xs4some.nl` / `www.xs4some.nl` →
`<html lang=en-us>`, `readefries.nl` / `de.readefries.nl` → `<html lang=fy>`,
`www.readefries.nl` → en-us (faithful to the source `nginx.conf` regex, which excludes
`www.`), shared assets not language-rewritten, `/healthz` → `ok`. Rebuilt cleanly from
a destroyed jail via Ansible, so the whole chain (create → template → hugo build) is
reproducible. Single-host until asgard exists; not yet fronted by `ingress`.

Config knobs: `web_jail_ip` — per-host in `../host-config/ansible/host_vars/`, since
`web` runs on both (`172.16.3.8` on midgard, `172.16.2.8` on asgard; see the
addressing table in `../README.md`) — plus `web_site_git_repo` and `web_site_git_tag`
(the git ref — branch, tag, or commit — to build; `main` by default) in
`../host-config/ansible/group_vars/all/vars.yaml`.

Still open:

- [ ] Automated content updates — deferred to the Forgejo runner jails (see above).
  For now, re-run the `web` role to pull + rebuild.
- [ ] Point `ingress`'s Caddyfile at `172.16.3.8:80` once `ingress` is built, and
  confirm ingress forwards the Host header (the language routing depends on it).

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit web_hosts --tags bootstrap,web
```

To publish a content change in the interim, just re-run the same command (the `web`
role fetches `web_site_git_tag` and rebuilds).
