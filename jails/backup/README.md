# Backup (FreeBSD jail)

A dedicated jail that backs up other jails' data to [Filen](https://filen.io) — the
FreeBSD-jail successor to the retired k3s per-service backup CronJobs, without a
container runtime. One backup jail per host backs up that host's service
jails (jail data is host-local).

## How it works

- **Tooling**: `rclone` (single Go binary, native Filen backend — `pkg install rclone`)
  instead of the k3s Node `@filen/cli`, plus `sqlite3` for consistent database
  snapshots. Both in [`bastille/Bastillefile`](bastille/Bastillefile).
- **Access**: each service jail's data directory is nullfs-mounted **read-only** into
  this jail (e.g. Vaultwarden's data at `/mnt/vaultwarden`). The backup jail can never
  write to the source.
- **Runner**: [`files/jail-backup.sh`](files/jail-backup.sh) `<name> <src> <filen_dest>
  [retention_days]` — snapshots the source, and if it finds a `db.sqlite3` folds the
  WAL in and runs `PRAGMA integrity_check` (aborting rather than uploading a corrupt
  backup), tars it, `rclone copyto`s to Filen, then `rclone delete --min-age Nd` prunes
  old archives. Same Filen account and `/backups/<svc>/` layout as the k3s backups.
- **Schedule + targets**: driven by `backup_jobs` in
  [`group_vars/all/vars.yaml`](../host-config/ansible/group_vars/all/vars.yaml) — the
  `backup` role turns each entry into a read-only mount and a cron line in the jail's
  `/etc/crontab`.

- **Router data**: the router containers' state (Zigbee2MQTT, AdGuard config, Mosquitto
  persistence) lives on the RB5009's USB disk, not in a jail. `backup_router_jobs` runs
  [`files/router-pull.sh`](files/router-pull.sh) first (an rclone SFTP mirror into
  `/var/db/router-pull/<name>` using a key-only `backup` user on the router) and then
  `jail-backup.sh` on that mirror, in one cron line. Details, the router user's limits and
  the `*.json` quirk: `router/README.md`, "Backups of the container state".
- **Moved services**: which jobs run is per host. Everything that moved to the edge VPS
  has its job in `host_vars/edge.yaml`; on mnemonic only Immich (`backup_sync_jobs`) and
  the router jobs remain. A job removed from the lists loses its cron line and its
  `check-backups` heartbeat check, but not its read-only mount or heartbeat file: clean
  those by hand (`bastille umount backup /mnt/<name>`, delete `/var/db/backup-heartbeat/<name>.ok`).

## Two runners: tar vs sync

There are two job types, driven by two variables. Pick by whether the data can be
tarred, not by preference.

| | `backup_jobs` → `jail-backup.sh` | `backup_sync_jobs` → `jail-sync.sh` |
|---|---|---|
| Method | `cp -a` → tar → upload archive | incremental `rclone sync` |
| Scratch space | needs a full copy of the dataset | none, streams |
| Nightly transfer | the whole archive, every night | only what changed |
| Point-in-time | dated tarballs | `--backup-dir` versions |
| Use for | small stateful services | anything large (the Immich library) |

`jail-backup.sh` **cannot** do the Immich library and must not be pointed at it: it would
need 18 GB+ of scratch space and re-upload everything nightly.

### Two things about `jail-sync.sh` that are load-bearing

**`--backup-dir` is what makes it a backup rather than a mirror.** A plain `rclone sync`
propagates deletions — delete a photo in Immich and the next run deletes it from Filen, so
the copy meant to protect against mistakes faithfully reproduces them. With `--backup-dir`,
anything deleted or overwritten is *moved* to `versions/<timestamp>/` and kept for
`retention_days`. Layered on Immich's own 30-day trash, that is ~60 days of protection.

**`min_entries` is a safety interlock.** `rclone sync` makes the remote match the source,
so an unmounted or failed-over dataset presenting as an empty directory would otherwise
empty the backup. The script refuses to run and exits non-zero, which goes stale and pages
rather than quietly destroying the remote copy.

### What gets excluded, and why that is a strategy and not a tweak

For Immich the job excludes `thumbs/**`, `encoded-video/**` and `upload/**`. Measured on
the real library: including them is 18,130 objects / 21.5 GiB; excluding them is 6,343
objects / 17.6 GiB. So they are **~18% of the bytes but ~65% of the file count** — and a
sync's recurring cost scales with files-to-compare, not bytes-transferred.

Immich regenerates both from the originals (Administration → Jobs), so the trade is CPU
time on restore, never lost data. `backups/` (Immich's own nightly `pg_dump`) is *not*
excluded and is the most important thing in the set: the photos also exist on the phones
that took them; the albums, faces and edits do not.

> Host coupling worth knowing: the backup jail runs on mnemonic and so does Immich —
> both permanently, single-host, since asgard's 2026-09 decommission. The
> promote-elsewhere scenario this originally guarded against no longer applies with
> one host, but the interlock stays: it's still real protection against an
> unmounted/failed dataset presenting as empty and wiping the remote copy.

This jail only ever does **one-way, dated** backups (tar + retention). It previously
also ran a live two-way Filen mirror here (`rclone bisync`, for the Syncthing
`Documents` folder), but that's been moved into the `syncthing` jail itself, using
`@filen/cli`'s own `filen sync --continuous` as a persistent service — see
[`../syncthing/README.md`](../syncthing/README.md) for why (and for the two data-loss
near-misses that motivated first trying `bisync` here, then moving off it entirely).

## Credentials

rclone's Filen remote (`/root/.config/rclone/rclone.conf`) is rendered by the `backup`
role from the vault: `filen_email`, `filen_password`, `filen_api_key` (the raw values;
the role obscures password + api_key with `rclone obscure` at deploy). The api_key is
new for rclone — export it once with the Filen CLI's `export-api-key` command (already
done and stored in the vault).

## Status

**Deployed and running on mnemonic** (2026-07-19) at `172.16.3.10`. Backs up the
`vaultwarden` jail daily at 03:00 to `filen:/backups/vaultwarden/`, 30-day retention.
Verified: a real run uploaded an archive that downloads back, extracts, passes
`PRAGMA integrity_check`, and contains the live cipher count. Existing k3s-era backups
in the same Filen folder are pruned by the same retention.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit backup_hosts --tags backup
```

Add a service to back up: append an entry to `backup_jobs` (name, src, mount, dest,
retention_days, schedule) and re-run — the role adds the mount + cron line.
