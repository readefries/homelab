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
- validates and reconciles Compose;
- enables the nightly backup timer.

Direct host access:

```sh
ssh -J readefries@172.16.3.46 debian@172.16.31.1
cd ~/homelab/linux
```

## Start and validate

```sh
./scripts/prepare.sh
./scripts/validate-compose.sh
./scripts/compose.sh up -d --build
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
