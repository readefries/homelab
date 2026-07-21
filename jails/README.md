# FreeBSD Jails (draft)

Status: sketch only — not deployed. Explores running the same use cases as the k3s
cluster (DNS, a web server, Vaultwarden) on two independent FreeBSD hosts.

## Why this looks different from the k3s side

Jails don't cluster the way k3s nodes do — there's no scheduler that spans hosts, no
shared control plane, no automatic rescheduling on failure. Each host owns its own
jails. So the pattern here is:

- **Ansible is the cross-host orchestrator** — same tool as the k3s side, just running
  `bastille` commands instead of `kubectl`/`helm`.
- **Bastille** manages jails per-host — closest thing to `docker compose` for jails
  (templated builds instead of raw `iocage`/`ezjail` commands).
- **Placement is static**, like the asgard/midgard split already is for Plex — you
  decide up front which host runs which jail, Ansible just applies it. No dynamic
  scheduling to build or maintain.
- **CARP** provides the shared-VIP failover that MetalLB gives the k3s side for free,
  for any service that should survive one host going down.
- **A single `ingress` jail is the front door** — one external IPv4, one Caddy instance
  bound to the CARP VIP doing hostname routing and TLS termination for everything else,
  the same job Traefik + cert-manager does on the k3s side. Backend jails only ever
  speak plain HTTP internally.
- **`dns` is active/passive across both hosts too**, since plain DNS (53) and DoT (853)
  aren't HTTP and can't ride through `ingress` — each host's `pf` redirects the CARP
  VIP straight to its own local `dns` jail instead (`dns-pf-redirect` role). `web` and
  `vaultwarden` stay pinned to one host each, same as before.

## Layout

Mirrors the existing `<service>/{k8s,helm}` + `host-config/ansible` split:

```
jails/
  host-config/ansible/     # bootstrap: bastille install, ZFS jail dataset, CARP
    inventory
    site.yaml
    group_vars/all.yaml
    roles/
      bastille-install/
      carp/
      ingress/
      dns/
      vaultwarden/
      web/
  ingress/                 # front door: Caddy, TLS termination, hostname routing
    README.md
    bastille/Bastillefile
  dns/
    README.md
    bastille/Bastillefile
  vaultwarden/
    README.md
    bastille/Bastillefile
  web/
    README.md
    bastille/Bastillefile
```

## Before this becomes real

Nothing here has been run against actual hardware. Fill in / verify before trying:

- Actual hostnames and IPs for the two FreeBSD boxes, plus per-jail IPs
  (`host-config/ansible/inventory`, `group_vars/all.yaml`)
- Network interface name and subnet for the CARP VIP
  (`host-config/ansible/roles/carp/tasks/main.yaml`)
- ZFS pool name for the jail dataset (`host-config/ansible/roles/bastille-install/tasks/main.yaml`)
- `Bastillefile` directive syntax — drafted from memory of Bastille's docs, not tested
  against a real install
- Whether `security/vaultwarden` is actually packaged for FreeBSD right now, or needs
  building from source (see `vaultwarden/README.md`)
- Whether Bastille can actually bind a jail to a host-level CARP VIP the way `ingress/`
  assumes, or whether that jail needs to be hand-rolled outside Bastille
  (see `ingress/README.md`)

## Open question worth sitting with

DNS and Vaultwarden are small and stateful — they don't need dynamic scheduling, so
jails + CARP is genuinely enough. If this exploration grows into wanting more dynamic
placement or self-healing, that's usually a sign the answer is "add these two hosts to
the k3s cluster" rather than building a second orchestration story from scratch.
