# FreeBSD/Bastille reference

`mnemonic`, the former single FreeBSD homelab host, was wiped and shipped to its
new owner on 2026-12-09. There is no `mnemonic` SSH target, no rollback copy there,
and no service should be deployed to or restored from that machine.

The current application stack is documented in [`linux/README.md`](../linux/README.md)
and managed by the `linux-edge` role. The files below remain for two limited
purposes:

1. reference for any FreeBSD workloads still retained on the separate `edge` VPS;
2. historical migration/rollback knowledge and reusable FreeBSD patterns.

Do not read an old per-service README as proof that the service is still a Bastille
jail. In particular, production mail, Caddy, Vaultwarden, Radicale, Pocket-ID,
metrics and Syncthing are operated from `linux/`.

## Repository layout

```text
jails/
  host-config/ansible/ # FreeBSD roles plus the active linux-edge role
  <service>/           # historical/edge Bastille templates and runbooks
  TODO.md              # remaining migration and operational work
```

The inventory deliberately uses separate identities:

- `edge`: retained FreeBSD VPS workloads and old Bastille roles;
- `edge_linux`: active Debian/rootless Podman stack at `172.16.31.1`.

## Active operational commands

Use the Linux role for the active stack:

```sh
cd jails/host-config/ansible
ansible-playbook -i inventory site.yaml --tags linux --limit edge_linux
```

Run a historical/legacy FreeBSD play only when it explicitly targets the `edge`
inventory identity. Do not target `freebsd_hosts`, and do not add mnemonic back to
the inventory: the old host no longer exists.

## Legacy network and naming notes

The former home host used `172.16.3.0/24` aliases and a CARP VIP. Those addresses
remain relevant only where the RouterOS configuration intentionally preserves a
VIP or DNS compatibility route. They must not be interpreted as live Bastille
addresses on mnemonic.

The router containers that replaced several old jails are documented in
[`router/README.md`](../router/README.md). Linux service ports, mounts, health checks
and hardening are defined in [`linux/compose.yaml`](../linux/compose.yaml).
