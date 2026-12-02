# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Repo Is

Infrastructure for a homelab running on **FreeBSD Bastille jails** on a single host, `mnemonic`, provisioned with Ansible, plus the config for the MikroTik RB5009 router. The primary domains are `xs4some.nl` and `readefries.nl`.

The old k3s cluster (Traefik, MetalLB, cert-manager, Longhorn, Helm charts, the k8s backup CronJobs) is **fully retired**. Mentions of k3s in jail READMEs and comments are migration history ("ported from the k3s ConfigMap"), not something still running.

## Common Commands

Ansible is **not** installed on the workstation host; run it from the `develop` distrobox (it has `ansible-core`, the collections from `requirements.yml`, and the vault password file at `~/.ansible_vault_pass` via the shared home dir):

```bash
cd jails/host-config/ansible
distrobox enter develop -- ansible-playbook -i inventory site.yaml                   # everything
distrobox enter develop -- ansible-playbook -i inventory site.yaml --tags <service>  # one jail, e.g. dns, ingress, caldav
distrobox enter develop -- ansible-playbook -i inventory site.yaml --tags bootstrap  # host: bastille, pkg branch, resolvers, CARP
```

Add `--check --diff` for a dry run — but note most jail roles apply their Bastille template via `command` tasks, which check mode skips, so a clean `--check` doesn't prove the live jail matches the repo.

Router CLI and a shell inside the network: `ssh -J readefries@172.16.3.46 admin@172.16.3.254` (the `router-shell` container on the RB5009, see `router/README.md`; it works from WireGuard too). Direct access to mnemonic (retiring): `ssh mnemonic`, then `sudo bastille list`, `sudo jexec <jail> ...`, `sudo bastille pkg <jail> ...`.

## Architecture

See `jails/README.md` for the full picture (addressing table, pkg branch, CARP) and `jails/<service>/README.md` for per-service runbooks.

- **One host**: `mnemonic`. A second host, `asgard`, was decommissioned 2026-09 (hardware sold). CARP and the pf redirects are still in place, now always held by mnemonic.
- **Network**: flat LAN `172.16.0.0/22`; jails get static `/32` aliases in `172.16.3.0/24`; `172.16.3.5` is the CARP VIP; gateway is the RB5009 at `.254`. IPv6 prefix `2a02:a457:f2c0::/48`.
- **Ingress**: a single Caddy `ingress` jail on the CARP VIP does hostname routing + automatic Let's Encrypt TLS for every HTTP service (`roles/ingress/templates/Caddyfile.j2`). Backends speak plain HTTP on their jail IPs. LAN-only routes carry an `@lan remote_ip` guard and need a split-horizon rewrite in AdGuard (see `router/adguard/AdGuardHome.yaml`; deploy by uploading it to `usb1/adguard/conf/` and restarting the container).
- **DNS**: AdGuard Home runs as a container on the RB5009 at `172.16.3.7` / `::7` (`router/adguard/`, `router/README.md` "Containers"; cut over from the `dns` jail 2026-11-12), port 53 plus DoH via ingress, upstream Quad9. DoT was dropped. Its `allowed_clients` must include every client subnet (LAN `/22`, WireGuard `172.16.30.0/24`, the IPv6 `/48`) — clients outside it are dropped silently. Authoritative DNS is on deSEC (the `authdns` jail was retired 2026-09).
- **Where things run** (2026-12-02): **nothing runs on mnemonic any more** — every jail there is stopped with `boot off` (kept as a rollback copy) and mnemonic is only in `freebsd_hosts` in the inventory, ready to be powered off. On the **edge VPS** (`host_vars/edge.yaml`): the `ingress` (all public/LAN HTTP sites, incl. the dns DoH, zigbee and staartklok routes), `backup`, `metrics`, `mail`, `vaultwarden`, `caldav`, `unifi`, `pocket_id`, `syncthing` and `redis` jails, plus Immich (podman containers, no ML container) and the router-image update check. On the RB5009 as containers (state on its USB disk `usb1`, which also carries the ConBee and P1 cable on the hub): AdGuard Home, Mosquitto (`172.16.3.15`), `p1meter`, `zigbee2mqtt`, `automations` and `envoy` (the Enphase solar gateway -> MQTT -> Grafana; see `router/README.md`). The moved jails' plays are commented out of `site.yaml` (or their inventory group now names the edge) so a playbook run doesn't restart the rollback copies. The router's netwatch (`router/rb5009-netwatch.rsc`) watches the edge host, the edge ingress and AdGuard; its WAN forwards to mnemonic (80/443 to the ingress, and port 22 to mnemonic's ssh, IPv4 and IPv6) are disabled, not deleted (re-enable with `/ip firewall nat enable [find comment~"ingress|midgard"]`-style finds). LAN-only names hosted on the edge resolve (AdGuard rewrites) to `172.16.3.50`, a router VIP that dst-nats to the edge ingress (`router/rb5009-edge-vip.rsc`), because a phone's carrier `10.x/8` route captures the edge's `10.20.0.0/24`. The only inbound from the internet now is WireGuard (UDP 51820, and 51821 from the edge) plus whatever UPnP maps.
- **Off-box**: the websites and the MTA-STS policy hosts are on **Codeberg Pages**, published from `codeberg.org/readefries/web` (since 2026-11-12). Remote access is **WireGuard on the RB5009** (`router/rb5009-wireguard.rsc`); Tailscale was retired 2026-11-11.

### Deployment model

- Each jail has `jails/<service>/bastille/Bastillefile` (+ optional `files/`) and an Ansible role in `jails/host-config/ansible/roles/<service>/` that creates the jail and runs `bastille template`.
- Templates are applied from the host's copy in `/usr/local/etc/bastille-templates/`. The `bastille-install` sync tasks are tagged `always`, so any `--tags <service>` run refreshes that copy first. A new jail needs entries in both sync loops in `roles/bastille-install/tasks/main.yaml`.
- Secrets live in `jails/host-config/ansible/group_vars/all/vault.yaml` (ansible-vault) and are rendered by roles from Jinja templates — never `CP`'d through a Bastillefile.
- Some configs are rewritten by the service itself (AdGuard normalises `AdGuardHome.yaml` on start), so compare semantically, not byte-for-byte.

### Packages

Host and jails track the `latest` pkg branch (`pkg_branch` in group_vars). Jails get a nightly ZFS-snapshotted upgrade (`jail-pkg-upgrade.sh`, 03:00, ntfy alert on failure); the host is upgraded by hand. `simdjson` is deliberately `pkg lock`ed in `syncthing` and `zigbee2mqtt` — see `jails/TODO.md`. Host kmods include the NIC driver (`realtek-rge-kmod` → `if_rge.ko`); make a boot environment (`bectl create`) before host upgrades.

### Backups

The `backup` jail tars each service jail's data (read-only nullfs mounts) and uploads it to Filen with rclone (`jails/backup/files/jail-backup.sh`, jobs in `backup_jobs` in group_vars). The router backs up its own containers' state (Z2M, AdGuard config, Mosquitto) to Filen with a container of its own (`router/backup`, `router/rb5009-backup.rsc`); the edge VPS has its own backup jail.

### Monitoring & alerting

`metrics` jail for dashboards/alerts (Grafana → ntfy), host-side Telegraf (`host-metrics` role), and simple check scripts with ntfy alerts on the host (`alerting` role: `check-jails.sh`, `check-zfs.sh`, `check-podman.sh`, …). `net-recover` self-heals mnemonic when it loses the LAN.

## Repo Layout

```
jails/                    # everything that runs on mnemonic
  README.md               # architecture, addressing, pkg branch
  TODO.md                 # the board
  host-config/ansible/    # inventory, site.yaml, group_vars/host_vars, one role per jail
  <service>/              # bastille/Bastillefile, files/, README.md (runbook)
router/                   # RB5009 RouterOS scripts (*.rsc) + README (design, cutover, WireGuard)
doorbell.yaml(.j2)        # ESPHome config for the ESP32 doorbell (talks to the mqtt jail)
.devcontainer/            # dev container with ansible + collections
```
