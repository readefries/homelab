# Upgrade plan: Immich 3.4.2 → 4.0 (draft, 2026-12)

> **Superseded in part by the Linux move:** the FreeBSD `edge` is gone and Immich is
> being rebuilt on the Debian `edge_linux` host (`linux/compose.yaml`, trial run
> documented in `linux/README.md` → "Immich"). The v4 plan below still applies to
> that deployment — the PG 19 / VectorChord 1.5.0 migration, image bumps and `/cache`
> mount are runtime-independent — but the concrete vars/scripts change from
> `group_vars`/`immich-stack.sh.j2` to `linux/.env`/`linux/compose.yaml`.

Current state: server `ghcr.io/daemonless/immich-server:3.4.2`, postgres
`ghcr.io/daemonless/immich-postgres:18` (PG 18 + VectorChord 0.5.3), no ML container,
single host `edge` (10.20.0.12), library on `zroot/immich/library`, offsite backup =
the Filen sync job only (the zrepl standby is gone with mnemonic/asgard).

## What v4 changes (and what it means for us)

| v4 change | Impact here |
|---|---|
| Default DB becomes **PostgreSQL 19 + VectorChord 1.5.0**; migrator image `postgres:19-vectorchord1.5.0-upgrade`; **downgrade unsupported** | Mandatory major-version DB migration of `zroot/immich/pgdata` (currently PG 18). daemonless has merged a `:19` tag (PR daemonless/immich-postgres#5). Rollback = ZFS snapshot, not a version downgrade. |
| Mobile app **v2 incompatible** with a v4 server | All phones must be on app v3+ before/while upgrading, or syncing breaks. |
| Shared links no longer allow uploads by default | Check any shared albums after upgrade. |
| Helmet security headers on by default | Only matters if the web UI is embedded in a frame somewhere. |
| New recommended **`/cache` mount** on the server container | Add a volume in `immich-stack.sh.j2`. Put it OUTSIDE `zroot/immich` (same reasoning as `zroot/immich-cache`: `-r` snapshots of the parent must stay atomic library+pgdata only). |
| **FUTO Backups** (built-in backup, restic + S3) in public beta | In 4.0.0 it targets **FUTO Cloud only** — own-S3 support is committed for before the paid transition (~mid-to-late Jan 2027, from $3/mo). Not usable against Filen/our own storage yet, and it becomes paid. **Decision deferred: keep the Filen sync job as the offsite copy; revisit when own-S3 ships.** |

## Pre-flight checklist

1. **Verify the images exist and pin them**: `ghcr.io/daemonless/immich-server:4.0.x`,
   `ghcr.io/daemonless/immich-postgres:19-vectorchord1.5.0-upgrade`, and the steady-state
   `:19-vectorchord1.5.0` / `:19`. Check the daemonless repos' release lag first — we bump
   deliberately, never `:latest`.
2. **Fresh, verified offsite backup.** With no standby, the Filen sync is the only second
   copy. Check the `immich` job's heartbeat is within `max_age_hours: 30`
   (`check-backups.sh`) and eyeball `filen:/backups/immich/current` before touching anything.
3. **Snapshot for rollback** (the documented pattern):
   `zfs snapshot -r zroot/immich@pre-4.0-YYYYMMDD` — atomic across `library` + `pgdata`.
4. **Mobile clients on app v3+** (v2 stops working against a v4 server).
5. ML is already off on the edge — nothing to do there.

## Upgrade steps

1. Stop the stack on edge: `service immich stop` (server first, then postgres — the script
   already does this order).
2. **DB migration (one-shot)**: run the postgres container once with the
   `:19-vectorchord1.5.0-upgrade` image against the existing `zroot/immich/pgdata` mount,
   let the migrator finish, then remove the container. Do NOT point the steady-state stack
   at the `-upgrade` image permanently.
3. Bump vars in `group_vars/all/vars.yaml`:
   - `immich_server_image: "ghcr.io/daemonless/immich-server:4.0.x"`
   - `immich_postgres_image: "ghcr.io/daemonless/immich-postgres:19-vectorchord1.5.0"` (or `:19`)
4. Edit `roles/immich/templates/immich-stack.sh.j2`: add the server `/cache` volume
   (dedicated dataset outside `zroot/immich`, e.g. reuse/recreate `zroot/immich-cache`),
   and make sure a changed `PG_IMAGE` recreates `immich-postgres` rather than starting the
   old-image container (`run_or_start` starts existing containers as-is, so `podman rm
   immich-postgres` after step 2, or add a recreate-on-image-change guard).
5. Deploy: `ansible-playbook -i inventory site.yaml --tags immich` (runs on edge).
6. Verify:
   - `podman ps` — `immich-server` and `immich-postgres` running; `check-podman.sh` silent.
   - `byld.readefries.nl` serves through the ingress jail; API answers on :2283.
   - Immich logs: no migration errors; DB reports PG 19 and VectorChord 1.5.0.
   - `immich-db-backup-*` nightly dump now lands as `*-v4.0.0-*` inside the library — the
     Filen sync picks it up automatically.
   - Re-check shared-link upload setting; confirm mobile clients reconnect.

## Rollback

Downgrade is unsupported upstream, so: `service immich stop`,
`zfs rollback -r zroot/immich@pre-4.0-YYYYMMDD`, restore the 3.4.2 / `:18` image pins,
`ansible-playbook ... --tags immich`, verify. The Filen backup is untouched throughout.

## Backups — explicitly unchanged

- zrepl replication: gone with the standby (single host since 2026-12); not coming back.
- The Filen `backup_sync_jobs` entry stays exactly as is — it is the only offsite copy and
  the restore path (library files + Immich's own `library/backups/*.sql.gz` dump).
- FUTO Backups: **revisit only when own-S3 support ships** (before the ~Jan 2027 paid
  transition). Until then it is FUTO-Cloud-only, beta, and paid — it does not replace
  anything we have. If/when it lands, evaluate whether a restic repo on an S3-compatible
  endpoint (e.g. Filen's S3 API, to be verified) could eventually replace the rclone sync
  job — but keep both until the replacement is proven.

## After a successful upgrade

- Update the status line in `jails/immich/README.md` (version, host) and this file's
  header (mark executed, record the snapshot name used).
