# Pocket-ID (FreeBSD jail)

Self-hosted OIDC provider, running as a Bastille jail. Used as **Tailscale's own
custom-OIDC identity provider** — family members (including kids) authenticate onto
the tailnet with a passkey instead of a GitHub/Google account. It is **not** wired up
as app-level SSO for Vaultwarden or Immich, by deliberate decision — those stay exactly
as they are. The one app-level exception (2026-11) is **Grafana** in the
[`metrics`](../metrics) jail, which logs in through a Pocket-ID OIDC client.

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
ssh mnemonic 'sudo bastille stop pocket_id'

# 2. asgard (or whichever is standby): final pull, then stop replicating so nothing
#    writes while the dataset moves.
ssh asgard 'sudo zrepl signal wakeup pocket_id_pull'   # wait for state=done
ssh asgard 'sudo service zrepl stop'

# 3. asgard: move the replica into place. No placeholder to destroy first (unlike
#    immich) — the standby never had a real zroot/bastille/jails/pocket_id at all.
ssh asgard 'sudo zfs rename zroot/zrepl-sink/zroot/bastille/jails/pocket_id zroot/bastille/jails/pocket_id'
ssh asgard 'sudo zfs inherit -r readonly zroot/bastille/jails/pocket_id && sudo zfs mount -a'
ssh asgard 'zfs get -r -o name,property,value readonly,mountpoint zroot/bastille/jails/pocket_id'  # confirm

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
**Deliberately public**, unlike immich/syncthing/zigbee — Pocket-ID exists
specifically to be Tailscale's own login provider, and a brand-new device isn't on
the tailnet yet when it needs to authenticate, so the IdP can't be gated behind the
network it grants access to.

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

### WebFinger

Tailscale's custom-OIDC domain verification (`login.tailscale.com/start/oidc`)
requires a WebFinger endpoint at `/.well-known/webfinger` on the domain of the
email address used for tailnet member accounts — which is the apex
`xs4some.nl`/`readefries.nl` site block, **not** `auth.xs4some.nl` itself.
Pocket-ID doesn't serve WebFinger natively (open upstream issues
[pocket-id/pocket-id#128](https://github.com/pocket-id/pocket-id/issues/128) and
[#24](https://github.com/pocket-id/pocket-id/issues/24)), so it's hand-rolled in the
Caddyfile, same shape as the existing `security.txt`/`mta-sts.txt` static
responses — except the `resource` query parameter has to be echoed into the JSON
body, which plain `respond` can't do (its body is a static string; only
`header`/`redir`/`reverse_proxy` expand `{placeholder}` tokens). That needs Caddy's
`templates` directive, with one confirmed-live gotcha: `templates` only processes
responses whose `Content-Type` is in its accepted mime list, which **defaults to
`text/html`/`text/plain`** — without an explicit `mime application/jrd+json` override
inside the `templates {}` block, the `{{placeholder ...}}` tokens pass through
completely unprocessed, verbatim, in the response body. (`http.handlers.templates`
itself is confirmed present in this FreeBSD pkg build of Caddy —
`caddy list-modules`.)

Verify with:
```sh
curl 'https://xs4some.nl/.well-known/webfinger?resource=acct:someone@xs4some.nl'
```

## Manual steps (Tailscale + Pocket-ID admin UI — not Ansible-driven)

1. In Pocket-ID's admin UI, create an OIDC client: redirect URI
   `https://login.tailscale.com/a/oauth_response`, scopes `openid profile email`.
   Default signing (RS256) already satisfies Tailscale's requirement (ES256 or
   RSA ≥2048-bit) — no config change needed.
2. Go through `login.tailscale.com/start/oidc`, verify domain ownership (exercises
   the WebFinger endpoint above), enter the Pocket-ID client ID/secret.
3. **No SCIM/user-provisioning** for custom OIDC on Tailscale — family members are
   still invited manually via the Tailscale admin console as before; Pocket-ID only
   changes *how they prove who they are* at login, not *how they get added*.
4. Domain verification "aligns the verified domain with your tailnet name" per
   Tailscale's own docs — the tailnet was previously identified by a GitHub login
   (`readefries@github`). Every device (laptop, phone, both hosts) will need to
   re-authenticate onto the tailnet once this is set up. Accepted, not a rollback
   trigger (no other users currently depend on the tailnet staying up
   uninterrupted).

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

**Deployed and live on mnemonic** (2026-09-08) at `172.16.3.20:1411`, fronted by
`ingress` at `https://auth.xs4some.nl` — confirmed serving Pocket-ID's login page
with its own nonce-based CSP intact. WebFinger confirmed working (`subject` echoes
the queried `resource`). zrepl replication to asgard confirmed running at the time
(both `immich_source`/`pocket_id_source` jobs healthy on mnemonic, both
`immich_pull`/`pocket_id_pull` completing cleanly on asgard, replica dataset
confirmed `readonly=on`) — **since disabled** along with asgard's 2026-09
decommission; Filen backup is the remaining data-safety net. Backup job confirmed
working end-to-end.

Not yet done:
- [ ] The promote runbook above is undrilled — do a real fail-over-and-back test
  before trusting it in an actual mnemonic outage.
- [ ] The Tailscale-side manual setup (client registration, domain verification,
  device re-authentication) — the infrastructure side is ready for it, but the
  actual cutover is a separate, user-initiated step.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --tags bootstrap,pocket_id,zrepl,ingress,alerting
```

(`ingress` tag needed too whenever the Caddyfile route/WebFinger block changes;
`zrepl` needed too whenever replication config changes; `bootstrap` needed whenever
`jails/backup/files/jail-backup.sh` or any Bastillefile changes — it's what
actually syncs those files to the host's local template cache before the
per-service role re-applies them.)
