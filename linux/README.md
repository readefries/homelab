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

### Spam filtering

Soverin receives all mail (MX) and rates it in `X-Soverin-Spam-Level` (stars); only
its INBOX is fetched, and its own threshold is set high. `mail-route` files 5 stars
or more in `Junk` (emptied after 30 days,
like the old `Spam` folders), unless the receiving mailbox knows the
sender and DMARC passes. Known means: mail from that domain was kept (any folder but
Junk, Spam, Trash and Unknown) or was sent to it; at shared providers such as Gmail
the full address counts. `known-senders` rebuilds that list hourly. The reason is in
each message's `X-Spam-Reason`. Nothing is rejected.

`blocked_senders` in `mail/mailboxes.json` lists domains that always go to `Junk` for
that one mailbox, known or not.

Rspamd scans every fetched message too, but its score is only recorded, in
`X-Rspamd-Score`: on real mail it missed the spam and flagged good messages.

Moving a message into `Junk` over IMAP trains Rspamd's Bayes filter as spam, moving
it out (except to `Trash`) as ham. One filter is shared by all mailboxes; it starts
scoring after 200 learned messages of each kind. Folders can be learned at once:

```sh
podman exec mail rspamc learn_ham /var/mail/vhosts/xs4some.nl/readefries/Maildir/.Archive.2026/cur
podman exec mail rspamc stat   # its counters lag behind
```

Check a folder first. The old `.Spam` folders were filled by Soverin and also hold
good mail, such as hospital appointments and newsletters.

The tokens live in a Redis inside the mail container (Unix socket only), stored in
`data/mail-runtime/rspamd/redis`. That is not in the nightly backup: after a loss,
train again.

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

`byld.readefries.nl` (LAN and WireGuard only in the Caddyfile) is served by
`immich-server` on `127.0.0.1:2283`. `immich.target` runs three Quadlet units on
the `homelab-immich` network:

| Unit | Image | State on `/srv/data2/homelab/immich/` |
|---|---|---|
| `immich-server` | `immich-server:v4.0.1`, pinned | `data/` → `/data`: `library/`, `upload/`, `thumbs/`, `encoded-video/`, `profile/`, `backups/` |
| `immich-postgres` | `postgres:19-vectorchord1.5.0`, pinned | `postgres/` → `/var/lib/postgresql` (PG 19 keeps its data in `19/docker` below it) |
| `immich-redis` | `valkey:9-alpine`, auto-updated | `redis/` → `/data` (job queue) |

- **Second disk:** every unit has `RequiresMountsFor=/srv/data2/homelab/immich`.
  Without the volume Immich stays down; a full volume only affects Immich.
- **No machine learning:** `IMMICH_CONFIG_MACHINE_LEARNING_ENABLED=false`, so
  smart search and face recognition are off.
- **Upgrades are manual:** the server migrates the database on start, and an
  image rollback doesn't undo that. Before bumping `linux_images.immich_server`,
  check the release notes (and the Postgres image the release ships with), and
  make sure a recent dump exists in `data/backups/`.

### Backup

`homelab-immich-sync.timer` (01:00) runs `scripts/media-sync.sh`, which syncs
`data/` to `filen:/backups/immich/current/`. Files that a run deletes or
overwrites move to `versions/<YYYYMMDD-HHMMSS>/`; those folders are pruned by
their name after 30 days, never by file age. `thumbs/`, `encoded-video/` and
`upload/` are skipped (regenerated by Immich). The database is covered by
Immich's own nightly dump in `data/backups/`, which the sync includes. The
script refuses to run when the source is unmounted, empty, or more than 5%
smaller than the backup; see the comments at the top of `media-sync.sh`.

Never prune `filen:/backups/immich` with `rclone delete --min-age`: rclone reads
each photo's original modification time, and such a prune deleted every photo
older than 30 days from this backup on 2026-12-19.

### Restore (done this way on 2026-12-21)

```sh
systemctl --user stop immich.target
# 1. Library, profile and dumps from Filen (read-only there), onto the data disk:
#    rclone copy filen:/backups/immich/current /srv/data2/homelab/immich/data
# 2. The skipped folders need their .immich marker or Immich won't start:
cd /srv/data2/homelab/immich/data
for d in thumbs encoded-video upload; do mkdir -p $d; cp -p library/.immich $d/; done
# 3. Start an empty database (move an old postgres/ aside first) and restore the
#    newest dump INTO the immich database. Dumps are a single-database pg_dump.
systemctl --user start immich-postgres.service
gzip -dc backups/<newest>.sql.gz \
  | sed "s/SELECT pg_catalog.set_config('search_path', '', false);/SELECT pg_catalog.set_config('search_path', 'public, pg_catalog', true);/g" \
  | podman exec -i immich-postgres psql --dbname=immich --username=postgres -q
# 4. Start the server (it migrates an older dump), then check:
systemctl --user start immich.target
./scripts/verify-restore.sh immich
```

Then run **Administration → Jobs → Generate Thumbnails → Missing** and
**Transcode Videos → Missing**.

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
