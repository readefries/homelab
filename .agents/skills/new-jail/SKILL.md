---
name: new-jail
description: Load this skill when creating or scaffolding a new FreeBSD Bastille jail service in this homelab repo — a new jails/<service>/ directory, its Ansible role, inventory/addressing, ingress route, backup job, or first deployment.
---

# New Bastille jail

This repo's jail pattern: `jails/<service>/bastille/Bastillefile` (+ optional
`files/`) defines the jail, an Ansible role in
`jails/host-config/ansible/roles/<service>/` creates and configures it, and
`site.yaml` ties them together. Before writing anything, read
`jails/README.md` and the closest existing service to the one being added
(e.g. `vaultwarden` for a stateful HTTP service with a secret).

## Checklist, in order

1. **Addressing** — pick the next free `172.16.3.x` (allocation ranges, not
   netmasks; each alias is a `/32`):
   - Single-host jail → `jails/host-config/ansible/group_vars/all/vars.yaml`.
   - Per-host jail (runs on several hosts, shared-IP) →
     `host_vars/<host>.yaml`. IPv6: jails use `::N` in `2a02:a457:f2c0::/64`
     (subnet 0 only).
2. **Bastillefile** — `jails/<service>/bastille/Bastillefile`:
   - First line of work: disable the kmods repo (useless in a jail, its
     mirror lookups abort pkg) — copy the `CMD mkdir -p /usr/local/etc/pkg/repos ...`
     line from any existing Bastillefile.
   - `PKG <packages>`, `SYSRC <service>_enable=YES`, nothing secret via `CP`.
   - Comment every non-obvious choice (why this package, which port, who
     renders which config). Jails track the `latest` pkg branch; remember
     ports have no maintainer scripts, so config migration across releases
     is manual (pkg-message).
3. **Ansible role** — `roles/<service>/tasks/main.yaml`, modeled on
   `roles/vaultwarden/tasks/main.yaml`:
   - `bastille create <service> {{ freebsd_release }} {{ <service>_jail_ip }}`
     with `creates:` (on the edge: bare address, loopback) and a group
     `when:` guard (`freebsd_hosts` vs `edge_nodes`).
   - `bastille template`, `bastille start`.
   - Secrets: variables in `group_vars/all/vault.yaml` (ansible-vault),
     rendered by a role Jinja template straight into the jail root
     (`template:` + `no_log: true` + correct owner). **Never** `CP` a secret
     through a Bastillefile.
4. **Wire into `bastille-install`** —
   `roles/bastille-install/tasks/main.yaml` has TWO sync loops, both need an
   entry: the Bastillefiles loop, and the `files/` loop **only if** the
   Bastillefile has a real (uncommented) `CP` line. These are tagged
   `always` so targeted runs refresh the host's template copy — forgetting
   one is the classic stale-template bug this repo has hit twice.
5. **Play in `site.yaml`** — `hosts: <service>_hosts`, `become: true`,
   `tags: [<service>]`.
6. **Inventory** — add the `<service>_hosts` group naming the target host.
   Mnemonic jails are retired (rollback copies, `boot off`): new jails go on
   the **edge VPS** (`edge_nodes`, see `host_vars/edge.yaml`) or stay on
   mnemonic only if they need the LAN. If a jail replaces a moved one, its
   play must be commented out of `site.yaml` so a run doesn't restart the
   rollback copy.
7. **Ingress (HTTP services)** — add a route to
   `roles/ingress/templates/Caddyfile.j2`. Backends speak plain HTTP on their
   jail IP. LAN-only routes carry an `@lan remote_ip` guard **and** need a
   split-horizon rewrite in `router/adguard/AdGuardHome.yaml` (deploy:
   upload to `usb1/adguard/conf/` on the router, restart the container).
8. **Backup** — stateful data: add a job to `backup_jobs` in group_vars
   (the `backup` jail tars each jail's data via read-only nullfs mounts and
   rclones to Filen).
9. **Runbook** — `jails/<service>/README.md`: what it is, ports, config
   locations, how to read logs, upgrade/rollback notes. Follow the shape of
   an existing runbook.

## Deploying

From the repo root (ansible runs in the `develop` distrobox, not on the host):

```bash
cd jails/host-config/ansible
distrobox enter develop -- ansible-playbook -i inventory site.yaml --tags <service>
```

`--check --diff` is a weak dry run: most roles apply the Bastillefile via
`command` tasks, which check mode skips. Verify the live jail afterwards
(`sudo bastille list`, `sudo jexec <service> ...` — see `CLAUDE.md` for
access paths; mnemonic access is being retired).
