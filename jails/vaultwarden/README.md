# Vaultwarden (FreeBSD jail)

Self-hosted password manager, running as a Bastille jail at `172.16.3.9`. Vaultwarden
listens on plain HTTP inside the jail — TLS terminates once, centrally, at the
[`ingress`](../ingress) front-door jail, which reverse-proxies to this jail. Stateful
and pinned to a single host (holds the real vault); deployed on **mnemonic**
permanently — asgard, the other candidate placement the inventory comment once
mentioned, was decommissioned 2026-09 before this was ever revisited.

## Components

- **Jail**: `vaultwarden`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages
  it directly — `vaultwarden` plus the
  separate `vaultwarden_web-vault` UI package. No build-from-source.
- **Runs as** the port's unprivileged `www` user on an internal HTTP port **8080**
  (not 80 — `www` can't bind privileged ports; the internal port is arbitrary behind
  `ingress`). Working dir `/usr/local/www/vaultwarden`; data in `data/`, UI in
  `web-vault/` there.
- **Config**: [`../host-config/ansible/roles/vaultwarden/templates/vaultwarden.env.j2`](../host-config/ansible/roles/vaultwarden/templates/vaultwarden.env.j2),
  read as a dotenv from the working dir. See the file header for the two jail-specific
  changes (IPv4 `ROCKET_ADDRESS`, port 8080). Rendered by the `vaultwarden` Ansible
  role (not CP'd by the Bastillefile, and living under the role's own `templates/`
  rather than this jail's directory, same as backup's `rclone.conf.j2` and
  syncthing's `filen-sync.env.j2`) because it carries `ADMIN_TOKEN`, a vault secret.
  SMTP is rendered there too: non-secret knobs come from `group_vars/all/vars.yaml`,
  and `SMTP_PASSWORD` comes from the vaulted variable
  `vaultwarden_smtp_password` in `group_vars/all/vault.yaml`.
- **Admin backend** (`/admin`): enabled via `ADMIN_TOKEN` (vault variable
  `vaultwarden_admin_token`). Gated LAN-only at the `ingress` Caddy layer (see
  `host-config/ansible/roles/ingress/templates/Caddyfile.j2`) — the rest of the site
  (API sync + web vault) stays internet-facing. To set/rotate the token:
  ```bash
  ansible-vault encrypt_string --name vaultwarden_admin_token "$(openssl rand -base64 48)"
  ```
  paste the resulting block into `group_vars/all/vault.yaml`, then re-run the deploy
  (below) — it re-renders the env file and restarts the service.

## Status

**Live and migrated on mnemonic** (2026-07-19) at `172.16.3.9:8080`, fronted by the
`ingress` jail at `https://vaultwarden.xs4some.nl` — **user tested login, works**. The
real vault data (3 users, 1170 ciphers, `rsa_key.pem`) was copied from the k3s vault
(live read-only `kubectl exec -- tar` of `/data`), extracted into
`/usr/local/www/vaultwarden/data/`, `chown www:www`, `integrity_check` ok. Reproducible
service build verified via destroy + Ansible rebuild.

Done since:

- [x] **Backups** — handled by the dedicated [`backup`](../backup) jail (rclone → Filen,
  daily 03:00, 30-day retention, restore-verified). Not a host cron.
- [x] **Fronted by `ingress`** at `vaultwarden.xs4some.nl` (Caddy → `172.16.3.9:8080`).


## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit vaultwarden_hosts --tags bootstrap,vaultwarden,ingress
```

(`ingress` tag needed too whenever the Caddyfile route changes, e.g. the `/admin` LAN-gate below —
same as [`syncthing`](../syncthing)'s deploy command.)
