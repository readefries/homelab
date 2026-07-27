# FreeBSD Jails

Status: **deployed and live** — the FreeBSD-jail counterpart to the k3s cluster,
running on **midgard** so far (asgard is planned but not yet running
FreeBSD/Bastille — see the inventory comments for per-service placement notes on
that). Several services here have fully superseded and replaced their original k3s
equivalents; the k3s side has been decommissioned for everything that's live here.

## Why this looks different from the k3s side

Jails don't cluster the way k3s nodes do — there's no scheduler that spans hosts, no
shared control plane, no automatic rescheduling on failure. Each host owns its own
jails. So the pattern here is:

- **Ansible is the cross-host orchestrator** — same tool as the k3s side, just running
  `bastille` commands instead of `kubectl`/`helm`.
- **Bastille** manages jails per-host — closest thing to `docker compose` for jails
  (templated builds instead of raw `iocage`/`ezjail` commands).
- **Placement is static** — you decide up front which host runs which jail
  (`host-config/ansible/inventory`), Ansible just applies it. No dynamic scheduling to
  build or maintain.
- **CARP** provides the shared-VIP failover that MetalLB gives the k3s side for free,
  for the services that need to survive one host going down (`ingress`, `dns`,
  `authdns`). Everything stateful (real data, no active/passive story) is pinned to a
  single host instead.
- **A single `ingress` jail is the front door** — one external IPv4, one Caddy instance
  bound to the CARP VIP doing hostname routing and TLS termination for everything else,
  the same job Traefik + cert-manager does on the k3s side. Backend jails only ever
  speak plain HTTP internally.
- **`dns`/`authdns` are active/passive across both hosts too**, since plain DNS (53)
  and DoT (853) aren't HTTP and can't ride through `ingress` — each host's `pf`
  redirects the CARP VIP straight to its own local jail instead (`*-pf-redirect`
  roles).

## Layout

```
jails/
  host-config/ansible/     # bootstrap: bastille install, ZFS jail dataset, CARP, roles
    inventory
    site.yaml
    group_vars/all/{vars.yaml,vault.yaml}
    roles/                 # one role per service, plus bastille-install/carp/*-pf-redirect
  ingress/                 # front door: Caddy, TLS termination, hostname routing (CARP)
  dns/                     # recursive resolver, active/passive (CARP)
  authdns/                 # authoritative hidden master (CARP, own VIP)
  vaultwarden/             # password manager, single-host
  syncthing/               # file sync, single-host
  caldav/                  # CalDAV/CardDAV (Radicale), single-host
  web/                     # static content, both hosts (no VIP — ingress proxies locally)
  backup/                  # rclone -> Filen backups for the other stateful jails
  mqtt/                    # Mosquitto broker for IoT/ESP32 devices + zigbee2mqtt
  zigbee2mqtt/             # bridges the ConBee II Zigbee coordinator to mqtt
  alerting/                # host-level ntfy.sh alerting (not a jail — see its README)
```

Each service directory follows the same `{README.md, bastille/Bastillefile,
files/}` shape (see any of the above for the pattern); `alerting/` is the one
exception (host-level checks, no jail of its own).

## Remaining from the original k8s-decommission plan

- **SSO** (a Pocket-ID/forward-auth replacement) — not yet started.

## Open question worth sitting with

DNS, Vaultwarden, Syncthing, and Caldav are small and stateful — they don't need
dynamic scheduling, so jails + CARP is genuinely enough. If this ever grows into
wanting more dynamic placement or self-healing, that's usually a sign the answer is
"add these hosts to the k3s cluster" rather than building a second orchestration
story from scratch.
