# UniFi Network Application (FreeBSD jail)

> Historical FreeBSD implementation. Production UniFi Network Application now
> runs in the Linux stack with MongoDB; see [`linux/README.md`](../../linux/README.md).

Controller for the UniFi access points. The old Bastille controller at the former
FreeBSD edge address is retired.
Replaces the controller built into the **UCG Fiber**, which is being sold — routing,
DHCP and NAT move to the **RB5009** (until now just the PoE switch); the APs stay. The
controller only manages the APs: nothing else on the network depends on it being up,
and APs keep serving clients with their last config while it's down.

Stateful (adoption keys, site config) and pinned to the `edge` host.

## Components

- **Jail**: `unifi`, FreeBSD `{{ freebsd_release }}` thin jail. `net-mgmt/unifi10`
  from the `latest` branch (10.6.106 at time of writing), pulling in `mongodb70` and
  `openjdk25`. MongoDB 5+ requires AVX on x86 — mnemonic has it.
- **Runs as** the port's own `unifi` user (uid/gid 975, created inside the jail by the
  package). The app spawns its own `mongod` on `27117`; MongoDB's own rc script stays
  disabled.
- **Paths** (inside the jail): everything lives under `/usr/local/share/java/unifi/`
  — `data/` (MongoDB, `system.properties`, keystore), `data/backup/autobackup/`
  (`.unf` autobackups), `logs/server.log` and `logs/mongod.log`.
- **Heap**: the rc script's default `-Xmx1024M`. Override with `unifi_javaflags` in the
  jail's rc.conf if the site ever outgrows it (it won't with a handful of APs).

## Ports

| Port | Proto | What | Reached via |
|---|---|---|---|
| 8443 | tcp | Web UI / API (HTTPS, self-signed) | `ingress` → `https://unifi.xs4some.nl` (LAN-only) |
| 8080 | tcp | Device inform | APs → jail IP directly |
| 3478 | udp | STUN | APs → jail IP directly |
| 10001 | udp | L2 discovery | broadcast — see below |
| 27117 | tcp | Embedded MongoDB | **blocked** on `rge0` by host pf |

**27117 is firewalled on purpose.** A shared-IP jail has no private loopback, so
mongod's `127.0.0.1` bind is rewritten to the jail's LAN address — unauthenticated,
LAN-wide, without the pf block the role adds. The app's own connection is jail-to-self
over `lo0` and isn't affected.

**L2 discovery won't find new APs here**: a shared-IP jail doesn't see the LAN's
broadcast on `10001` the way a controller on a gateway does. That only matters for
*adopting* new or factory-reset devices — once adopted, an AP informs to a stored URL
and never broadcasts again. For new devices, either:

- `ssh ubnt@<ap-ip>` (default `ubnt`/`ubnt` after a reset) and run
  `set-inform http://172.16.3.22:8080/inform`, or
- have the RB5009's DHCP server hand out **option 43** pointing at `172.16.3.22`, so any
  reset AP finds the controller on its own. Do this once the RB5009 is the DHCP server.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit edge --tags unifi,backup,ingress
```

`backup` has to run after `unifi`: its nullfs mount needs the autobackup directory the
Bastillefile creates. `ingress` picks up the `unifi.xs4some.nl` route; the
split-horizon rewrite is managed in `router/adguard/AdGuardHome.yaml`. First start
takes a minute or two while MongoDB initialises —
watch `logs/server.log` before opening the UI.

After first deploy, in the UI: **Settings → System → General → Inform Host override**
→ `172.16.3.22`. Without it, the controller hands APs whatever address it guesses for
itself.

## Migration from the UCG Fiber

The goal is to move the APs **with their config**, not re-adopt them from scratch.

1. **Check versions.** A backup restores only into the *same or newer* Network version.
   Compare the UCG's Network version (Settings → Control Plane → Updates) with the jail's
   (`pkg info unifi10`). If the UCG is ahead, wait for the port to catch up.
2. **Download a backup** from the UCG: Settings → System → Backups → *Download* (Network
   app only, not the full UniFi OS console backup).
3. **Restore it into the jail** — on first visit, the setup wizard offers *Restore from
   backup*. Then set the Inform Host override above.
4. **Hand the APs over.** On the UCG: Settings → System → *Export Site* (on some versions,
   *Migrate Devices*). Give it `http://172.16.3.22:8080/inform`; it pushes the new inform
   URL to every AP, and they reappear connected in the jail's UI. If one stays
   disconnected, `set-inform` it by hand (above). It may need a second `set-inform`
   after the jail shows it pending.
5. **Confirm** all APs show *Online* on the jail's controller and clients are connected,
   **before** the UCG is unplugged.

Gateway-only settings on the UCG (WAN, firewall, port forwards, DHCP, VLAN routing) do
**not** carry over to the RB5009 — they have to be rebuilt in RouterOS. Before the
cutover, remember these in particular:

- WAN 80/443 forward to the ingress CARP VIP `172.16.3.5`.
- Default gateway stays `172.16.3.254`, so nothing here has to change. Static
  `defaultrouter` is set on the hosts because DHCP here doesn't hand out a router option.
- DHCP pool `172.16.0.0/23`, with DNS pointing at the `dns` jail.
- Any VLANs/SSID-to-VLAN mappings the APs use: the VLAN *tags* stay in the controller
  config, but the RB5009 must trunk and route them.

## Backups

Handled by the [`backup`](../backup) jail (rclone → Filen, daily 03:00, 30-day
retention): UniFi's own `.unf` **autobackups** are nullfs-mounted read-only into the
backup jail. The live MongoDB isn't copied, because a file-level copy of a running mongod
isn't consistent. Set the autobackup schedule to **daily** in Settings → System →
Backups so there's always a fresh `.unf` to pick up. To restore, feed the `.unf` to a
fresh jail's setup wizard.

## Status

**Historical mnemonic deployment** (2026-10-02) at `172.16.3.22`: unifi10 10.6.106, the setup
wizard is reachable both directly (`:8443`) and through `ingress`, `27117` is confirmed
blocked from the LAN, and the backup nullfs mount and cron entry are in place. The APs
were moved over by remove-and-readopt (not Export Site), with `set-inform` for the
first ones. The RB5009 now hands out DHCP option 43, so reset or new APs find the
controller on their own. The UCG Fiber is retired; see [`router/`](../../router).

Harmless noise in `server.log` on this platform, so don't chase it:
`failed to locate ubnt_sdnotify_jni` (systemd notify) and `Cannot preload the ULP
manifest` (looks for UniFi OS's `127.0.0.1:9080`, which only exists on consoles).
`28082/tcp` is a second HTTPS listener for the same UI, not an extra service.
