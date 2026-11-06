# FreeBSD Jails

Status: **deployed and live** on **mnemonic** — the only host, since **asgard was
decommissioned 2026-09** (hardware sold). See the inventory comments for per-service
placement notes, and `jails/host-config/ansible/inventory`'s top comment for what
retiring asgard changed (and deliberately didn't change — CARP/pf-redirect stay in
place rather than being ripped out, since they're still correct with one node).

## Architecture

There's no scheduler that spans hosts — each host owns its own jails. The pattern:

- **Ansible is the cross-host orchestrator** — running `bastille` commands against both
  hosts from `jails/host-config/ansible/`.
- **Bastille** manages jails per-host via templated builds (`bastille template`).
- **Placement is static** — you decide up front which host runs which jail
  (`host-config/ansible/inventory`), Ansible just applies it.
- **CARP** provides shared-VIP failover for the services that need to survive one host
  going down (`ingress`, `dns`) — historically, when there were two hosts. With only
  mnemonic now, CARP just always holds the VIP there; left running rather than replaced
  with a plain static alias, since it's still correct behavior for one node and ripping
  it out would touch pf-redirect/ingress for no operational gain. Everything stateful is
  pinned to a single host regardless.
- **A single `ingress` jail is the front door** — one Caddy instance bound to the CARP
  VIP doing hostname routing and TLS termination for everything else. Backend jails
  only ever speak plain HTTP internally.
- **`dns` used to be active/passive across both hosts too**, since plain DNS (53) and
  DoT (853) aren't HTTP and can't ride through `ingress` — each host's `pf` redirects
  the CARP VIP straight to its own local jail instead (`dns-pf-redirect`). `authdns`
  (authoritative DNS) ran the same way on its own dedicated VIP until its retirement
  (2026-09) — zone authority moved elsewhere, and its role/docs were removed.

## Addressing

The LAN is one flat **`172.16.0.0/22`**. Its top two `/24`s were carved into static
jail space, one per host (`172.16.2.0/24` for asgard, `172.16.3.0/24` for mnemonic),
with the last octet held identical across the pair so an address read as *"which host
. which jail"* at a glance. asgard's `.2` range is gone with the hardware; everything
below now lives in mnemonic's `.3` range:

| | mnemonic | defined in |
|---|---|---|
| `dns` | `172.16.3.7` | `host_vars/mnemonic.yaml` |
| `web` | `172.16.3.8` | `host_vars/mnemonic.yaml` |
| `ingress` | `172.16.3.11` | `host_vars/mnemonic.yaml` |
| `vaultwarden` | `172.16.3.9` | `group_vars/all/vars.yaml` |
| `backup` | `172.16.3.10` | `group_vars/all/vars.yaml` |
| `syncthing` | `172.16.3.13` | `group_vars/all/vars.yaml` |
| `caldav` | `172.16.3.14` | `group_vars/all/vars.yaml` |
| `mqtt` | `172.16.3.15` | `group_vars/all/vars.yaml` |
| `zigbee2mqtt` | `172.16.3.16` | `group_vars/all/vars.yaml` |
| `unifi` | `172.16.3.22` | `group_vars/all/vars.yaml` |
| `automations` | `172.16.3.23` | `group_vars/all/vars.yaml` |

DHCP hands out the bottom `/23` (`172.16.0.0`–`172.16.1.255`); `.254` is the gateway;
`172.16.3.5` is the CARP VIP (permanently held by mnemonic now) — there used to be a
second one, `172.16.3.6`, dedicated to authdns, retired along with that role (2026-09).

Two rules followed from this split, both now vestigial with one host but left as-is
rather than collapsed for cosmetics:

- **Jails that ran on both hosts were addressed per host.** These are shared-IP
  (non-VNET) jails, so the address is a real alias on the host's `rge0` and ARPs on
  the LAN — one value shared by both hosts would be a duplicate-address conflict, not
  an isolated namespace. Hence `host_vars` for `dns`/`web`/`ingress` (and, while it
  existed, `authdns`).
- **Single-host jails stay in `group_vars`.** `ingress` reverse-proxies to `vaultwarden`
  /`syncthing`/`caldav` locally now; these addresses being host-independent stopped
  mattering once there was only one host to be independent of, but nothing needed
  changing for that to keep working.

The `/24`s above are **allocation ranges, not netmasks** — nothing configures a `/24`
anywhere. Each jail address is aliased as a `/32` (`bastille create` passes a bare
address for a shared-IP jail and `jail(8)` defaults `ip4.addr` to `/32`). That is the
correct form: the `/22` connected route belongs to the host interface itself
(`host_ip0`/`host_ip1`, both `/22`), and giving an in-subnet alias the full prefix
only duplicates it.

## Packages

Hosts and jails track the **`latest`** pkg branch, not FreeBSD's default `quarterly`
(`pkg_branch` in `group_vars/all/vars.yaml`, split into `host_pkg_branch` /
`jail_pkg_branch` so the host can be held back independently).

Why: `quarterly` freezes upstream versions and takes only selected fixes — roughly
Debian stable, with thinner backporting. That's what left Vaultwarden stale enough
that the Bitwarden clients refused it.

What it costs: FreeBSD ports have **no maintainer scripts**. Nothing migrates a
changed config format and nothing handles the service across an upgrade — when a
release needs manual intervention the port prints a `pkg-message` to stdout, and
that's the whole mechanism. Unattended, that goes to a logfile nobody reads. So the
nightly upgrade is no longer a bare `bastille pkg ALL upgrade -y`; it's
`jail-pkg-upgrade.sh`, which ZFS-snapshots each jail first, keeps the last 7
snapshots, and sends an ntfy alert on failure. To roll one back:

```sh
bastille stop <jail>
zfs rollback -r zroot/bastille/jails/<jail>@pkg-<tag>
bastille start <jail>
```

The branch is set via `/usr/local/etc/pkg/repos/FreeBSD.conf`, which overrides the
base `/etc/pkg/FreeBSD.conf` without editing a file the OS owns. Two FreeBSD 15
specifics worth knowing before touching it: the ports repo is named **`FreeBSD-ports`**
(not the bare `FreeBSD` of 14 and earlier), and getting that name wrong silently
defines an unrelated second repo instead of overriding — no error, and you quietly
stay on quarterly. The kmods repo carries the branch inside its path
(`kmods_<branch>_1`); hosts point it at the same branch, jails disable it outright.

It's written in **three** places, and all three are needed: the host's own
`/usr/local/etc/pkg/repos/`, the release skeleton under
`/usr/local/bastille/releases/<release>/` so newly created jails inherit it, and a
loop over every existing jail. Seed-time config only reaches jails built afterwards —
see the `creates:`/`bastille_resolv_conf` note in `bastille-install` for the same trap
hit twice.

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
  vaultwarden/             # password manager, single-host
  syncthing/               # file sync, single-host
  caldav/                  # CalDAV/CardDAV (Radicale), single-host
  web/                     # static content (no VIP — ingress proxies locally)
  backup/                  # rclone -> Filen backups for the other stateful jails
  mqtt/                    # Mosquitto broker for IoT/ESP32 devices + zigbee2mqtt
  zigbee2mqtt/             # bridges the ConBee II Zigbee coordinator to mqtt
  unifi/                   # UniFi Network Application (AP controller), single-host
  automations/             # MQTT home automations (hallway + outside light), stateless
  p1meter/                 # smart meter P1 port (USB) -> mqtt, stateless
  metrics/                 # Telegraf -> VictoriaMetrics -> Grafana (grafana.xs4some.nl)
  redis/                   # Immich's job queue (stateless)
  codeberg-runner/         # FreeBSD-native Forgejo Actions runner (bsd:host label)
  immich/                  # photos — podman/ocijail containers, NOT a Bastille jail
  alerting/                # host-level ntfy.sh alerting (not a jail — see its README)
  tailscale/               # host-level subnet routers (not a jail — see its README)
```

Each service directory follows the same `{README.md, bastille/Bastillefile,
files/}` shape (see any of the above for the pattern), with two exceptions:

- `alerting/` — host-level checks, no jail of its own.
- `tailscale/` — host-level too, and for a harder reason: a `tun` interface **cannot** be
  created inside a shared-IP jail or an ocijail container at all (`SIOCIFCREATE2:
  Operation not permitted`), even with `--privileged`. A subnet router is a routing
  function like `pf` and `carp`, not an application. See its README for the full test
  matrix.
- `immich/` — **no `bastille/Bastillefile`, because there is no Bastille jail to
  template.** Immich has no FreeBSD port and neither does its required VectorChord
  postgres extension, so it runs as native FreeBSD OCI containers under podman/ocijail
  — a second jail runtime alongside Bastille, managed separately. That is a real cost,
  paid knowingly; `jails/immich/README.md` has the full reasoning and
  `jails/immich/spike/RESULTS.md` has what was actually verified on the hardware.
  Its job queue is the ordinary Bastille jail in `redis/`, deliberately kept out of
  that runtime.

The immich exception also propagates into alerting: `check-jails.sh` derives its
expected-jail list from every `*_hosts` inventory group, so `immich_hosts` and
`immich_ml_hosts` are excluded via `alerting_non_bastille_groups` and covered by
`check-podman.sh` instead. Any future non-Bastille service needs the same treatment,
in the same commit as its inventory group.

## Open items

- **SSO** (a Pocket-ID/forward-auth replacement) — not yet started.
