# Backup (FreeBSD jail)

A dedicated jail that backs up other jails' data to [Filen](https://filen.io) — the
FreeBSD-jail equivalent of the k3s per-service backup CronJobs ([`backup/`](../../backup)),
without a container runtime. One backup jail per host backs up that host's service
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
- **One-way mirrors**: [`files/jail-sync.sh`](files/jail-sync.sh) `<name> <src>
  <filen_dest>` — a plain `rclone sync`, no archive/retention, for data that IS meant
  to live in Filen as a live-mirrored folder (e.g. Syncthing's `Documents` folder →
  `filen:/Documents`), not a dated backup. Driven by `sync_jobs` in the same
  `group_vars` file, same read-only-mount mechanism as `backup_jobs` but a separate
  cron block running `jail-sync.sh` instead.

## Credentials

rclone's Filen remote (`/root/.config/rclone/rclone.conf`) is rendered by the `backup`
role from the vault: `filen_email`, `filen_password`, `filen_api_key` (the raw values;
the role obscures password + api_key with `rclone obscure` at deploy). The api_key is
new for rclone — export it once with the Filen CLI's `export-api-key` command (already
done and stored in the vault). When `jails/` moves to the repo root this is the same
vault the k3s side already uses.

## Status

**Deployed and running on midgard** (2026-07-19) at `172.16.3.10`. Backs up the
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

Add a one-way Filen mirror instead (no retention, just a live-mirrored folder):
append an entry to `sync_jobs` (name, src, mount, dest, schedule) and re-run.
