# Debian edge stack

This directory is the active Debian 13 recovery/production stack for the homelab.
It runs with rootless Podman Compose on the `edge_linux` inventory host
(`172.16.31.1`) and replaces the former mnemonic-based service deployment.

## Services

- Caddy ingress
- Dovecot/Postfix/Rspamd/getmail/Unbound mail
- Vaultwarden
- Radicale
- vdirsyncer calendar feeds and Soverin relays
- Pocket-ID
- UniFi Network Application and private MongoDB
- Redis
- Immich (server + Postgres with VectorChord; no ML container — smart search and
  face detection are off, 4 vCPU / 8 GB is too small for the ML worker)
- VictoriaMetrics and Grafana
- Telegraf
- Syncthing with an optional two-way Filen mirror

The RB5009 separately runs AdGuard Home, Mosquitto, zigbee2mqtt, p1meter,
automations and envoy as RouterOS containers.

## Managed deployment

```sh
cd jails/host-config/ansible
ansible-playbook -i inventory site.yaml --tags linux --limit edge_linux
```

The `linux-edge` role:

- synchronizes this directory while preserving `data/`, `backups/` and `restore/`;
- renders `.env` and `.env.secrets` values from the Ansible vault;
- configures rootless Podman, WireGuard, systemd user units and fail2ban;
- renders one Quadlet unit per container (`templates/quadlet/` in the role), builds
  the local images and starts the workloads listed in
  `linux_quadlet_enabled_workloads`;
- enables the nightly backup timer.

Each container is a systemd user unit, grouped per workload: `edge.target` (Caddy),
`mail.target`, `vault.target`, `identity.target`, `calendar.target`,
`unifi.target`, `metrics.target` and `sync.target`, all under `homelab.target`,
which starts at boot. Startup waits for health checks, failed or unhealthy
containers are restarted, and workloads don't depend on each other. See
[QUADLET-MIGRATION.md](QUADLET-MIGRATION.md).

Direct host access:

```sh
ssh -J readefries@172.16.3.46 debian@172.16.31.1
cd ~/homelab/linux
```

## Start and validate

```sh
systemctl --user status homelab.target          # everything
systemctl --user restart metrics.target         # one workload
systemctl --user status mail.service            # one container
journalctl --user -u mail.service -f            # its logs
./scripts/preflight.sh
./scripts/smoke-test.sh
./scripts/smoke-mail.sh
./scripts/verify-restore.sh
```

Check the stack and mail:

```sh
podman ps
podman inspect mail \
  --format 'readonly={{.HostConfig.ReadonlyRootfs}} health={{.State.Health.Status}}'
podman logs --tail=100 mail
```

Caddy starts independently of backend health. A stopped backend returns 502 for
that route without taking unrelated services down.

## Security

Production containers use:

- rootless Podman and seccomp;
- `no-new-privileges`;
- capabilities dropped, then only required capabilities restored;
- read-only roots;
- explicit tmpfs and persistent bind mounts;
- CPU and memory limits.

The disposable profiles and measured evidence are in `hardening/`.

Mail generates Dovecot, Postfix and Unbound configuration under
`/run/mail-config`. `/var/spool/postfix` and Rspamd state are persistent bind
mounts, so queued mail and filter state survive recreation.

## Data, backups and restore

Application state is under the ignored `data/` directory:

- `data/mail`, `data/getmail`, `data/mail-tls`;
- `data/mail-runtime/postfix-spool`, `data/mail-runtime/rspamd`;
- `data/vdirsyncer/status` for persisted feed/relay reconciliation state;
- `data/unifi-*` for UniFi configuration, `.unf` backups and MongoDB;
- service databases and sync state for the remaining containers.

The nightly backup timer runs `scripts/backup-upload.sh`. A dry restore is
available before replacing live data:

```sh
./scripts/restore-download.sh all
./scripts/restore-apply.sh SERVICE --dry-run
```

Apply a real restore only while the target service is stopped:

```sh
./scripts/restore-apply.sh SERVICE
./scripts/verify-restore.sh SERVICE
```

The restore code keeps previous data under `restore/previous-<timestamp>/`.

UniFi's local admin password is `unifi_admin_password` in the Ansible vault.
The controller's Inform Host is `172.16.31.1`; the RB5009 temporarily DNATs the
old `10.20.0.22:8080` inform destination there until all devices have permanently
learned the new URL.

CalDAV backups bundle `.vdirsyncer-state` with the Radicale collection archive.
Restoring CalDAV stops both containers and atomically restores the collection data
and sync state before starting them again.

## Second disk

The OVH additional volume (50 GiB, `sdb`) is an ext4 filesystem labelled `data2`,
mounted at `/srv/data2`. Stack data for it goes under `/srv/data2/homelab`, owned
by `debian`.

It is kept out of the boot path on purpose. On the old FreeBSD host this volume
was striped into the root ZFS pool, and the VPS no longer booted: its BIOS loader
only sees the boot disk. So here:

- root, `/boot` and GRUB stay on `sda`; never use LVM, RAID or a root-filesystem
  grow across both disks;
- `/etc/fstab` mounts it by UUID with
  `nofail,x-systemd.device-timeout=10s` (the role's `data-disk.yaml`), so boot
  only *wants* `srv-data2.mount`; a missing or broken volume costs 10 seconds,
  not the host;
- the unmounted mount point is an immutable root-owned directory, so nothing
  fills the root disk while the volume is absent;
- a Quadlet unit that stores data there must declare
  `RequiresMountsFor=/srv/data2` in `[Unit]`, so it stays down without the
  volume instead of starting on an empty directory.

Ansible mounts the volume but never formats it. The one-time setup (done
2026-12-21) was:

```sh
d=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_83f55a48-c695-4686-b729-44300c6782b5
sudo wipefs -a "$d"
printf 'label: gpt\ntype=linux, name=data2\n' | sudo sfdisk "$d"
sudo mkfs.ext4 -L data2 -m 1 "$d-part1"
sudo blkid "$d-part1"   # copy the UUID into linux_data_disk_uuid
```

To check that a missing volume doesn't block boot: detach it in the OVH panel,
reboot, confirm `homelab.target` is active, then reattach it.

## Immich

`byld.readefries.nl` (LAN-only in the Caddyfile, same `@lan` shape as grafana) is
served by `immich-server` on `127.0.0.1:2283`. Postgres runs as `immich-postgres`
(`data/immich-postgres`, image `ghcr.io/immich-app/postgres:18-vectorchord0.5.3`,
currently pinned to match the FreeBSD deployment's PG 18 / VectorChord 0.5.3); the
existing `redis` container is the job queue (`REDIS_HOSTNAME=redis`). The library
lives at `data/immich` (mounted as `/data`, the v3.2+ media location: `library/`,
`thumbs/`, `encoded-video/`, `upload/`, `backups/`).

Backups: `immich` is a service in `backup-upload.sh` / `restore-download.sh` /
`restore-apply.sh` / `verify-restore.sh`. The snapshot copies `data/immich` minus
the regenerable `thumbs/`, `encoded-video/` and `upload/` trees — Immich's own
nightly database dump (`data/immich/backups/*.sql.gz`) rides along, and that dump
is the restore path for the DB (a filesystem copy of `pgdata` is not restorable).
Note the asymmetry this creates: restoring the `immich` service restores the
library and the DB *dump*, but the live database in `data/immich-postgres` is only
covered by that dump's age (24 h RPO). A full database restore is `pg_restore` of the
newest `backups/*.sql.gz` into a fresh `immich-postgres` — drill that before
relying on it.

### Trial run (do this before trusting the backup)

```sh
cd ~/homelab/linux
cp .env.example .env   # local recovery lab; real secrets come from ../.env.secrets
./scripts/prepare.sh
./scripts/validate-compose.sh
./scripts/compose.sh --profile immich up -d --build redis immich-postgres immich-server
podman ps   # both immich containers healthy

# ingest something real (or one test photo via the API/UI), then:
./scripts/backup-upload.sh immich          # uploads to filen:/backups/immich
./scripts/restore-download.sh immich
./scripts/restore-apply.sh immich --dry-run  # extracts + validates the archive
# then the destructive drill: stop server, delete a file from data/immich/library,
./scripts/restore-apply.sh immich            # real restore, keeps old data in restore/previous-*/
./scripts/verify-restore.sh immich
```

Trial run 2026-12-19 (local lab, v3.4.2 + `postgres:18-vectorchord0.5.3`): bring-up,
snapshot, full wipe of `data/immich`, restore and `verify-restore.sh immich` all
passed. Three real bugs were found and fixed by that trial:

1. **PG 18 images mount at `/var/lib/postgresql`, not `/var/lib/postgresql/data`**
   (pg_ctlcluster layout) — mounting at `.../data` makes the entrypoint refuse to
   start. The compose file also needs a tmpfs on `/etc/postgresql` (entrypoint
   renders `postgresql.conf` there) despite `read_only: true`.
2. **Excluding `thumbs/`, `encoded-video/`, `upload/` wholesale broke cold restores**:
   Immich's StorageService refuses to boot when those folders (with their `.immich`
   markers) are missing. `backup-snapshot.py` now excludes only their *contents* and
   always keeps/recreates the `.immich` markers.
3. **`restore-apply.sh` assumed `data/<dir>` exists** — on a fresh host the `mv` of
   the old directory failed and aborted the restore after the service was already
   stopped. The move-aside is now conditional.

Also: the immich-server image has `curl` but not `wget` — healthcheck uses
`curl -f http://127.0.0.1:2283/api/server/ping`.

## Mail

See [`jails/mail/README.md`](../jails/mail/README.md) for the active Linux
mail runbook; the path is retained to avoid breaking existing links, but the
implementation is no longer a Bastille jail.

The current DANE TLSA hash is:

```text
_25._tcp.mail.xs4some.nl. TLSA 3 1 1
6cb8e1c5c51ee8f0a0a4327f79e08f8a8afa4e8345351512b9f6e776b59edf31
```

Verify it against Caddy's current certificate before changing DNS/MX state.

## Syncthing and Filen

`Documents` and `Music` are restored one-way from Filen before the two-way mirror
is enabled. A fresh host receives a new Syncthing device ID and must be paired
with each client. Check folder counts and one complete Filen mirror cycle before
enabling pairing for a new device.

The public sync endpoint is `172.16.31.1:22000`, with discovery/QUIC on `21027`;
WireGuard clients must retain `172.16.31.0/24` in `AllowedIPs`.
