# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with this repository.

## What This Repo Is

Homelab infrastructure for the domains `xs4some.nl` and `readefries.nl`.

The active application stack runs on the Debian `edge_linux` host with rootless
Podman Compose. The MikroTik RB5009 provides the home network, WireGuard, LAN
services and several USB-backed router containers. Public static sites and the
MTA-STS policies are published from `codeberg.org/readefries/web`.

The former FreeBSD host `mnemonic` was wiped and shipped to its new owner on
2026-12-09. Its Bastille files, FreeBSD roles and historical runbooks remain in
`jails/` only as reference or for the separately retained `edge` FreeBSD workloads.
Never suggest SSH access to mnemonic, start a jail there, or treat its stopped
rollback copies as available.

## Active Linux Deployment

The maintained application stack is under `linux/`. Deploy it with:

```sh
cd jails/host-config/ansible
ansible-playbook -i inventory site.yaml --tags linux --limit edge_linux
```

The development environment normally has Ansible and the vault password installed.
The role syncs `linux/`, renders secrets, configures rootless Podman, renders one
Quadlet unit per container and manages WireGuard, systemd user units, backups and
fail2ban. Containers are grouped into workload targets (`mail.target`,
`edge.target`, ...) under `homelab.target`, which starts at boot.

Direct host access is through the LAN jump host:

```sh
ssh -J readefries@172.16.3.46 debian@172.16.31.1
systemctl --user status homelab.target
systemctl --user restart mail.service
```

The old `develop` distrobox command is acceptable on workstations without a native
Ansible installation.

## Architecture

- **Linux edge stack:** Caddy, mail, Vaultwarden, Radicale, Pocket-ID, UniFi,
  VictoriaMetrics, Grafana, Syncthing/Filen and supporting workers, each a Quadlet
  unit. Immich (v4, no machine learning) keeps all its state on the second disk,
  `/srv/data2`.
- **Mail:** the Linux `mail` container is the current production service. Generated
  daemon config is under `/run/mail-config`; persistent state is under `linux/data/`.
- **Router:** AdGuard Home, Mosquitto, zigbee2mqtt, p1meter, automations, envoy and
  backup run as RouterOS containers using USB storage.
- **Ingress:** Caddy serves public and LAN-only routes. Backend failures return a
  route-specific 502 without taking unrelated services down.
- **Network:** home LAN `172.16.0.0/22`, router `.254`, Linux edge
  `172.16.31.1`, RouterOS VIP `172.16.3.50`, and WireGuard subnets
  `172.16.30.0/24` and `172.16.31.0/24`.
- **Off-box:** websites and MTA-STS are on Codeberg Pages; authoritative DNS is on
  deSEC; Tailscale is retired.

## Security and Backups

Production containers use rootless Podman, seccomp, `no-new-privileges`, explicit
capability subsets, read-only roots and writable tmpfs/bind mounts. Preserve those
controls when changing the Quadlet templates in
`jails/host-config/ansible/roles/linux-edge/templates/quadlet/`.

Linux application state is under the ignored `linux/data/` directory. The nightly
`backup-upload.sh` snapshots state and uploads service archives to Filen. The router
also has an independent USB-to-Filen backup container.

Secrets live in the Ansible vault and ignored `.env.secrets`; never commit them.

## Repository Layout

```text
linux/                    # active Debian/rootless Podman stack and runbooks
jails/                    # retained FreeBSD edge/reference configuration and history
  README.md
  TODO.md
  host-config/ansible/
router/                   # RB5009 RouterOS scripts and container definitions
workstation/              # containers for the laptop, not deployed by Ansible
doorbell.yaml(.j2)        # ESPHome doorbell configuration
.devcontainer/            # development environment with Ansible and Podman socket
```

Treat current `linux/` and `router/` documentation as operational truth. Treat
references to mnemonic, k3s, or old Bastille deployments in retained historical
files as migration notes, not active infrastructure.
