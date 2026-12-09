# Pocket-ID (FreeBSD jail)

> Historical Bastille implementation. Production Pocket-ID now runs in the Linux
> stack; use [`linux/README.md`](../../linux/README.md).

Self-hosted OIDC provider, running as a Bastille jail. Built as **Tailscale's
custom-OIDC identity provider**; Tailscale was retired on 2026-11-11 (remote access is
WireGuard on the router now, see [`router/`](../../router)). Its only client today is
**Grafana** in the [`metrics`](../metrics) jail. It is **not** wired up as app-level
SSO for Vaultwarden or Immich, by deliberate decision.

## Components

- **Jail**: `pocket_id`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages
  it directly (`www/pocket-id`, plus `sqlite3` for the backup script's checkpoint/
  integrity tooling — same reason [`vaultwarden`](../vaultwarden)'s Bastillefile adds
  it). No build-from-source, unlike [`immich`](../immich).
- **Runs as** the port's own dedicated `pocket-id` user (not `www` — this port creates
  its own service account), listening on **1411**. Config at
  `/usr/local/etc/pocket-id.env` (the rc.d script's own default path — see
  `files/pocket-id.in` in the FreeBSD ports tree). Data at `/var/db/pocket-id/data/`
  — confirmed live, **not** the upstream Docker image's `/app/data` path. The SQLite
  db there is `pocket-id.db` (not `db.sqlite3`), alongside `-wal`/`-shm` and an
  `uploads/` dir for app images.
- **Config**: [`../host-config/ansible/roles/pocket_id/templates/pocket-id.env.j2`](../host-config/ansible/roles/pocket_id/templates/pocket-id.env.j2)
  — `APP_URL` (the public issuer URL, `https://auth.xs4some.nl`), `TRUST_PROXY=true`
  (required — it sits behind `ingress`), `ENCRYPTION_KEY_FILE` pointing at a
  separately-rendered key file. Both rendered by the `pocket_id` Ansible role (not
  CP'd by the Bastillefile), same "secrets never go through Bastillefile CP" pattern
  as Vaultwarden's `ADMIN_TOKEN`. The key itself is `pocket_id_encryption_key` in
  `group_vars/all/vault.yaml`; rotate the same way Vaultwarden's README documents for
  `ADMIN_TOKEN` (`ansible-vault encrypt_string`, paste the block in, re-run deploy).
- **Ownership gotcha**: the `pocket-id` user only exists inside the jail's own passwd
  database (created by the port's postinstall), not on the host — so
  `ansible.builtin.file`'s `owner:`/`group:` can't reference it by name the way
  Vaultwarden's role references `www` (a base-system user present on both host and
  jail). The role looks up the real numeric uid/gid from inside the jail
  (`bastille cmd pocket_id id -u/-g pocket-id`) rather than hardcoding a number,
  since each host's independent pkg install could allocate a different one.

## Design — floating alias + zrepl, not LAN-only

Unlike [`syncthing`](../syncthing)/[`caldav`](../caldav)/Vaultwarden (single-host,
no failover), Pocket-ID follows [`immich`](../immich)'s **active/warm-standby**
pattern: `pocket_id_active_host` (group_vars) is the single source of truth,
`pocket_id_jail_ip` (`172.16.3.20`) is a floating alias that moves with it (same
mechanism as `immich_jail_ip` — see that README's own explanation), and the
`zrepl` role replicates the jail's data to the standby every 15 minutes.

This is actually **simpler** than immich's replication: because Pocket-ID is a real
Bastille jail (unlike immich, which runs under podman specifically because neither
it nor its Postgres extension has a FreeBSD port), Bastille already keeps the jail's
`jail.conf` fragment inside the same parent ZFS dataset as its `/root`
(`zroot/bastille/jails/pocket_id` and `.../root`, confirmed via `zfs list -r
zroot/bastille`). Replicating that whole parent recursively means the replica
arrives on the standby with its own `jail.conf` already in place — the standby
never runs `bastille create` at all, unlike immich's standby (which gets an empty
placeholder dataset pre-created). **This exact mechanic — promoting a replicated
Bastille jail — has no other precedent in this repo and has not been drilled.**
Treat it the same way immich's own promote runbook is treated: documented, not yet
exercised for real. The `zrepl` role itself is shared with immich (generalized into
a `zrepl_jobs` list in `group_vars/all/vars.yaml` — each job gets its own port,
8888 for immich, 8889 for pocket_id, since they're distinct zrepl TLS listeners on
the same source host).

### Promote runbook (HISTORICAL — asgard decommissioned 2026-09, zrepl disabled)

This runbook depended on a second host and the `zrepl` role, both gone now (hardware
sold; `zrepl` hard-asserts exactly two `freebsd_hosts` and its play in `site.yaml` is
commented out). Kept below for reference in case a second host is ever added again —
it was undrilled even when asgard existed, so treat it as a starting point, not a
tested procedure.

```sh
# 1. mnemonic (or whichever is currently active): stop serving.
ssh <former-active-host> 'sudo bastille stop pocket_id'

# 2. asgard (or whichever is standby): final pull, then stop replicating so nothing
#    writes while the dataset moves.
ssh <former-standby-host> 'sudo zrepl signal wakeup pocket_id_pull'   # wait for state=done
ssh <former-standby-host> 'sudo service zrepl stop'

# 3. asgard: move the replica into place. No placeholder to destroy first (unlike
#    immich) — the standby never had a real zroot/bastille/jails/pocket_id at all.
ssh <former-standby-host> 'sudo zfs rename zroot/zrepl-sink/zroot/bastille/jails/pocket_id zroot/bastille/jails/pocket_id'
ssh <former-standby-host> 'sudo zfs inherit -r readonly zroot/bastille/jails/pocket_id && sudo zfs mount -a'
ssh <former-standby-host> 'zfs get -r -o name,property,value readonly,mountpoint zroot/bastille/jails/pocket_id'  # confirm

# 4. Flip the variable and re-run:
#    pocket_id_active_host: asgard   <- group_vars/all/vars.yaml
ansible-playbook -i inventory site.yaml --tags pocket_id,zrepl,ingress,alerting
```
The old host keeps its stale `zroot/bastille/jails/pocket_id` tree as a manual
safety copy until the new replica is confirmed healthy — same as immich's runbook.

### The rc.conf alias-slot coupling

`pocket_id_alias_index: 5` continues immich's contiguous slot sequence (0-3 CARP,
4 immich/immich-ml). This is only safe **while `pocket_id_active_host` ==
`immich_active_host`** (both `mnemonic` today) — FreeBSD's netif stops applying
`ifconfig_*_aliasN` variables at the first missing index on boot, so if either
service is ever promoted independently, the host left with a gap in that sequence
would need an ansible re-run to bring its alias back after its NEXT reboot (the
live `ifconfig alias` command the role also runs isn't affected — only the
boot-time rc.conf application is). Narrow and self-healing, not eliminated; noted
rather than hidden.

## Ingress

`https://auth.xs4some.nl` → `172.16.3.20:1411` via the `ingress` Caddy jail.
**Public**, unlike immich/syncthing/zigbee. That was required while it was
Tailscale's login provider (a new device wasn't on the tailnet yet when it had to log
in). With Grafana as the only client, and Grafana itself LAN-only, this could now be
gated `@lan` too — not done yet.

Uses `security_headers_no_csp` (a variant of the shared `security_headers` Caddy
snippet with the `Content-Security-Policy` line removed), **not** the normal
`security_headers` snippet used everywhere else. Confirmed live: Caddy's `header`
directive runs at a fixed point in Caddy's pipeline regardless of file order, so it
**replaces** whatever CSP the upstream response already carried rather than merging
with it — and Pocket-ID's own CSP includes a per-response nonce
(`script-src 'self' 'nonce-...'`) that its frontend's inline WebAuthn/passkey
scripts need to execute at all. The blanket `security_headers` snippet silently
replaced it with `default-src 'self'`, which would have broken passkey login
outright. The other headers (HSTS, X-Frame-Options, Referrer-Policy,
Permissions-Policy, `-Server`) are still applied.

### WebFinger (removed)

The apex `xs4some.nl` block used to serve a hand-rolled `/.well-known/webfinger` for
Tailscale's custom-OIDC domain verification. Removed with Tailscale (2026-11-11); see
git history if it's ever needed again.

## Backup

Handled by the dedicated [`backup`](../backup) jail, same as every other small
stateful jail here — `src` points directly at `/var/db/pocket-id/data` (mirroring
Vaultwarden's convention of pointing at its own `data` subdirectory), daily 03:00,
30-day retention. `jail-backup.sh`'s SQLite checkpoint/integrity step was
generalized from a hardcoded `db.sqlite3` filename to a glob (`*.sqlite3 *.db`) to
cover Pocket-ID's `pocket-id.db` without breaking Vaultwarden's existing job.
Manually verified once: checkpoint + `PRAGMA integrity_check` both pass, archive
uploads to `filen:/backups/pocket_id/`.

## Status

**Historical mnemonic deployment** (2026-09-08) at `172.16.3.20:1411`, fronted by
`ingress` at `https://auth.xs4some.nl` — confirmed serving Pocket-ID's login page
with its own nonce-based CSP intact. zrepl replication to asgard confirmed running at the time
(both `immich_source`/`pocket_id_source` jobs healthy on mnemonic, both
`immich_pull`/`pocket_id_pull` completing cleanly on asgard, replica dataset
confirmed `readonly=on`) — **since disabled** along with asgard's 2026-09
decommission; Filen backup is the remaining data-safety net. Backup job confirmed
working end-to-end.

Not yet done:
- [ ] The promote runbook above is undrilled — do a real fail-over-and-back test
  before trusting it in an actual mnemonic outage.
- [ ] Gate `auth.xs4some.nl` to `@lan` now that Tailscale is gone (see Ingress).
- [ ] Delete the Tailscale OIDC client in Pocket-ID's admin UI.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --tags bootstrap,pocket_id,zrepl,ingress,alerting
```

(`ingress` tag needed too whenever the Caddyfile route changes;
`zrepl` needed too whenever replication config changes; `bootstrap` needed whenever
`jails/backup/files/jail-backup.sh` or any Bastillefile changes — it's what
actually syncs those files to the host's local template cache before the
per-service role re-applies them.)
