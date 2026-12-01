# zigbee2mqtt

> **Moved 2026-12-01:** this now runs as a container on the RB5009 (image
> `codeberg.org/readefries/zigbee2mqtt`, Z2M 2.14.3 plus an RFC 2217 proxy, built by
> [`router/zigbee2mqtt/build.sh`](../../router/zigbee2mqtt/build.sh); see "Zigbee2MQTT" in
> [`router/README.md`](../../router/README.md)). The ConBee II is on the router's USB hub.
> Same address (`172.16.3.16`), same MQTT topics, the network was resumed from the
> dongle, no re-pairing. The jail below is stopped with `boot off` and kept for rollback:
> re-add its play in `site.yaml`, plug the ConBee back into mnemonic and copy
> `usb1/zigbee2mqtt/{database.db,devices.yaml,groups.yaml}` back to `/var/db/z2m`.
> Backups of the live data are pulled from the router by the backup jail (see "Backups
> of the container state" in `router/README.md`), into the same
> `filen:/backups/zigbee2mqtt`.

## The original jail

New jail (no k3s equivalent existed) at `172.16.3.16`, bridging a ConBee II Zigbee
coordinator (USB) to the [`mqtt`](../mqtt) jail. Pinned to whichever host the dongle
is physically plugged into — currently **mnemonic** — no CARP/active-passive story,
same rationale as vaultwarden/syncthing/caldav (it holds/depends on real hardware
state).

## Components

- **Jail**: `zigbee2mqtt`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD ships a
  real prebuilt package (`comms/zigbee2mqtt`, currently 2.0.0, pulls in `node20` as a
  dependency) — no npm/node-gyp build-from-source needed, unlike most other
  platforms.
- **Runs as** the port's own dedicated `z2m` user/group (auto-created at pkg-install
  time, same idea as radicale/vaultwarden's own service users).
- **Config**: `/var/db/z2m/configuration.yaml` — ships in git with an `MQTT_JAIL_IP`
  placeholder for `mqtt.server`, bound to the real `mqtt` jail IP by the
  `zigbee2mqtt` Ansible role (same pattern as caldav's `CALDAV_JAIL_IP`).
- **Data**: `/var/db/z2m/` (device pairing database, network key, logs) — this is the
  one thing that actually matters to back up: losing it means re-pairing every
  Zigbee device from scratch. Included in `backup_jobs`.
- **Frontend**: web UI on port **8080**, LAN-only for now (not proxied through
  `ingress` — no public need, it's just the pairing/admin UI). Reach it directly at
  `http://172.16.3.16:8080` from the LAN.
- **`permit_join`**: `false` by default in `files/configuration.yaml` (deliberately
  not left open) — flip to `true` via the frontend or the config when actually
  pairing a new device, then back to `false` once done.

## Hardware: USB passthrough

FreeBSD jails don't get USB devices "for free" — the ConBee II has to be explicitly
unhidden into the jail via a devfs ruleset (see the `zigbee2mqtt` Ansible role,
`zigbee2mqtt_devfs_ruleset` in `group_vars/all/vars.yaml`, currently ruleset `20`).

Confirmed via `usbconfig`/`dmesg` on mnemonic: the ConBee II enumerates as `umodem0`
(a CDC-ACM class device — **not** the `uftdi` driver some other USB-serial adapters
use), giving `/dev/cuaU<N>` (+ `.init`/`.lock`). The devfs ruleset unhides those
nodes, keeping their default host-assigned `uucp:dialer 0660` ownership — devfs's
`user`/`group` rule actions resolve names against the **host's** `/etc/passwd`, and
the jail's own `z2m` user only exists inside the jail (created by the pkg at
install time), so devfs can't hand the device straight to it by name (fails with
`devfs rule: error converting to integer: z2m`). Instead, the jail's `z2m` user is
added to the (host-default) `dialer` group via `jexec zigbee2mqtt pw groupmod
dialer -m z2m` (idempotent, re-run by the Ansible role every time), which grants
access via the group bit on the unhidden device.

**The `cuaU<N>` unit number is not stable.** Repeated open/close cycles on the
serial port — e.g. while z2m is crash-looping — toggle DTR/RTS, which causes the
ConBee II to reset and re-enumerate under the next free `ucom` unit. It drifted
from `cuaU0` to `cuaU1` during initial debugging (~29 resets while working through
the broken-package issue below). Both `cuaU0` and `cuaU1` are unhidden by the devfs
ruleset defensively. If z2m ever fails to open the serial port again (after a host
reboot, dongle replug, or another crash loop), re-check with `usbconfig`/`ls
/dev/cuaU*` on mnemonic and update `serial.port` in
`jails/zigbee2mqtt/files/configuration.yaml` (and the devfs ruleset's unhide list,
if it drifts to a unit beyond 0/1) to match, then re-run the role.

## The FreeBSD package is broken out of the box

`comms/zigbee2mqtt` as shipped doesn't actually run: several of its pnpm-managed
dependencies (`rimraf`, its sub-dependency `glob`, and likely others) are missing
their compiled `dist/` output in the poudriere-built package, and the package
itself ships no prebuilt `dist/` either — z2m's `cli.js` tries a `pnpm run build` on
first start if it's missing, which fails outright since the base package has no
pnpm/python/make toolchain at all (`pnpm: not found`).

The `zigbee2mqtt` Ansible role now fixes this automatically on every run:
1. Installs `python3` and `gmake` into the jail (needed by `node-gyp` to compile
   the native addons z2m depends on for real serial-port access —
   `unix-dgram` and `@serialport/bindings-cpp` — FreeBSD's base `cc`/`clang` is
   already there, just not a C build toolchain wired up for node-gyp).
2. Runs a full `corepack pnpm@9.15.3 install --frozen-lockfile` inside the jail
   (pinned to the exact pnpm version in `node_modules/.modules.yaml`'s
   `packageManager` field — `corepack pnpm@latest` resolves to a build that
   needs Node 22+, incompatible with this package's Node 20 dependency). This
   repopulates every dependency's `dist/` from the lockfile, including
   `devDependencies` (needed for the next step).
3. Runs `corepack pnpm@9.15.3 run build` once to produce z2m's own
   `dist/` (its `tsc` output) — idempotent, guarded by `dist/.hash` existing.
4. Restarts the `z2m` service if the build task actually ran.

No `npm` binary exists in the jail image (only `node` + `corepack`) — this is all
driven through `corepack`. If this turns out to be a known/reported FreeBSD ports
bug, it may be worth filing upstream; for now the Ansible role's fix is the
supported path (a fresh `bastille pkg zigbee2mqtt install -y` or jail recreate will
need this role to run again to work).

## Adapter settings

`serial.adapter: deconz` (ConBee II uses dresden elektronik's deCONZ firmware/
protocol — **not** `zstack`, which is what the upstream sample config assumes for
the more common ITead/Sonoff zstack-based dongles).

## Deploy

```bash
ansible-playbook -i inventory site.yaml --tags bootstrap,zigbee2mqtt --limit mnemonic
```

Requires the `mqtt` jail to already be deployed (its IP is baked into this jail's
config at deploy time). The `bootstrap` tag is needed on a first deploy so the
Bastillefile/files get synced to the template dir before `bastille template` runs.

## Status

Deployed and verified working end-to-end 2026-07-26: bridge reports
`{"state":"online"}` on `zigbee2mqtt/bridge/state`, coordinator identified as a
`ConBee2/RaspBee2`, connected to the `mqtt` jail at `172.16.3.15:1883`, frontend
reachable at `http://172.16.3.16:8080`. No k3s equivalent ever existed for this
service.
