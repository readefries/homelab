# Vaultwarden (FreeBSD jail)

Self-hosted password manager, running as a Bastille jail at `172.16.3.9`. Migrated
from the old k3s deployment (now decommissioned — see Status below). Vaultwarden
listens on plain HTTP inside the jail — TLS terminates once, centrally, at the
[`ingress`](../ingress) front-door jail, which reverse-proxies to this jail. Stateful
and pinned to a single host (holds the real vault); deployed on **midgard** for the
migration (revisit placement when asgard exists — see the inventory comment).

## Components

- **Jail**: `vaultwarden`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages
  it directly — `vaultwarden` (matches the k3s image version 1.36.0 exactly) plus the
  separate `vaultwarden_web-vault` UI package. No build-from-source.
- **Runs as** the port's unprivileged `www` user on an internal HTTP port **8080**
  (not 80 — `www` can't bind privileged ports; the internal port is arbitrary behind
  `ingress`). Working dir `/usr/local/www/vaultwarden`; data in `data/`, UI in
  `web-vault/` there.
- **Config**: [`files/vaultwarden.env`](files/vaultwarden.env), read as a dotenv from
  the working dir. Originally ported from the retired k3s deployment's env vars; see
  the file header for the two jail-specific changes (IPv4 `ROCKET_ADDRESS`, port 8080).

## Status

**Live and migrated on midgard** (2026-07-19) at `172.16.3.9:8080`, fronted by the
`ingress` jail at `https://vaultwarden.xs4some.nl` — **user tested login, works**. The
real vault data (3 users, 1170 ciphers, `rsa_key.pem`) was copied from the k3s vault
(live read-only `kubectl exec -- tar` of `/data`), extracted into
`/usr/local/www/vaultwarden/data/`, `chown www:www`, `integrity_check` ok. Reproducible
service build verified via destroy + Ansible rebuild.

Done since:

- [x] **Vault data migrated + cut over** — jail is now the authoritative HTTPS endpoint.
- [x] **k3s vaultwarden retired** (2026-07-26) — namespace deleted from the cluster
  (`kubectl delete namespace vaultwarden`), manifests/role removed from this repo. The
  jail had already been the sole live endpoint since the migration above; the k3s
  namespace was only kept around as a fallback and its daily backup CronJob (`0 1 * * *`
  in practice) was still uploading redundant, non-checkpointed archives to Filen.
- [x] **Backups** — handled by the dedicated [`backup`](../backup) jail (rclone → Filen,
  daily 03:00, 30-day retention, restore-verified). Not a host cron.
- [x] **Fronted by `ingress`** at `vaultwarden.xs4some.nl` (Caddy → `172.16.3.9:8080`).


## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit vaultwarden_hosts --tags bootstrap,vaultwarden
```
