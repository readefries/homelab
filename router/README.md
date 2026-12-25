# Router: MikroTik RB5009UPr+S+

The RB5009 replaces the **UCG Fiber** as the router: KPN PPPoE, NAT, DHCP, the IPv4
and IPv6 firewalls, and IPv6 RA for the LAN. **Live since 2026-10-02**: all three
scripts below are applied and validated. It doubles as the PoE switch it was before. The UniFi controller now runs on the Debian Linux edge host
(`linux/`).

| File | When |
|---|---|
| [`rb5009-prestage.rsc`](rb5009-prestage.rsc) | Any time while the UCG still routes. Changes nothing on the LAN. |
| [`rb5009-cutover.rsc`](rb5009-cutover.rsc) | During the swap, after the UCG is off. |
| [`rb5009-wan-ether1.rsc`](rb5009-wan-ether1.rsc) | **Applied 2026-12-25.** One-off move of the WAN from the SFP module to `ether1` on the running router. Not needed after a reset. |
| [`rb5009-dns-redirect.rsc`](rb5009-dns-redirect.rsc) | After the cutover. Sends plain DNS to Google (`8.8.8.8`, `8.8.4.4` and their IPv6 addresses) to the dns jail. Add more resolvers via the `hijacked-dns` address lists. |
| [`rb5009-guest-vlan.rsc`](rb5009-guest-vlan.rsc) | Any time after the cutover. Adds the isolated guest WiFi VLAN — see "Guest WiFi" below. |
| [`rb5009-wireguard.rsc`](rb5009-wireguard.rsc) | Any time after the cutover. WireGuard remote access (`wg-home`) — see "WireGuard" below. |
| [`rb5009-wireguard-edge.rsc`](rb5009-wireguard-edge.rsc) | Site-to-site WireGuard (`wg-edge`) to the edge VPS. Its own interface, in no interface list: the edge may only reach the home jails, LAN/WireGuard may reach the edge. Header has the design and the follow-up on the edge. |
| [`rb5009-netwatch.rsc`](rb5009-netwatch.rsc) | **Applied 2026-11-12.** Router-side ntfy alerts when mnemonic, DNS (the adguard container) or ingress stops answering — the one alert path that doesn't run on mnemonic. Fill in `<NTFY_TOPIC>` first. |
| [`rb5009-containers.rsc`](rb5009-containers.rsc), [`-cutover`](rb5009-containers-cutover.rsc), [`-rollback`](rb5009-containers-rollback.rsc) | AdGuard Home + Mosquitto as containers on the router, replacing the dns and mqtt jails — see "Containers" below. |

Written against RouterOS **7.24.4** (the router runs **7.25** since 2026-11). Both files are **run-once** (`add` lines aren't
idempotent). To re-apply after changes, edit the live config, or reset and re-import
both.

### After a reset

Restoring a recent `.backup` file on this same router is quicker and complete. To
rebuild from this repository instead (not tested on a real reset yet):

1. Reset **with** the default configuration: the scripts use its `bridge` and its
   `LAN`/`WAN` lists. Connect to `ether2`–`ether8`, on `192.168.88.1`. `ether1` is WAN.
2. Upload and import `rb5009-prestage.rsc`, then `rb5009-cutover.rsc`, with KPN's fibre
   box cabled to `ether1`. Reconnect on `172.16.3.254`.
3. Import the other scripts from the table that are in use. `rb5009-wan-ether1.rsc`,
   `rb5009-containers-cutover.rsc` and `-rollback` are for one-off moves.

Not in any script: the admin password and SSH keys, NTP servers, static DHCP leases, and
the `limit-200mbit-upload` queue.
The WireGuard scripts generate new keys, so the phone, laptop and edge need them too.

## Design

**WAN**: KPN FTTH at 1G. A KPN fibre box connects by copper to `ether1` (a 2.5G port),
which stays on autonegotiation with PoE off. The SFP+ cage is unused; it held the WAN on
an S-RJ01 module until `rb5009-wan-ether1.rsc`. PPPoE on VLAN 6 with baby jumbo
frames: port MTU 1512, VLAN 1508, PPPoE 1500, so there's no 1492 MSS penalty. MSS
clamping is there only as a fallback. Fixed IPv4 `86.83.157.220`. IPv6 `/48`
(`2a02:a457:f2c0::/48`) via DHCPv6 prefix delegation. This is the only DHCPv6 in the
setup, and it's WAN-side.

**LAN**: one flat untagged `172.16.0.0/22` on the bridge, no VLANs.

- **Gateway**: `172.16.3.254`. mnemonic has it as a static `defaultrouter`, so it has to
  stay this.
- **DHCP**: the bottom `/23`, minus `.0.1–.0.19` and mnemonic's static `.0.8`/`.0.244`.
  DNS `172.16.3.7`, option 43 → UniFi controller `172.16.31.1`; the temporary
  `10.20.0.22:8080` DNAT bridge is managed by
  `rb5009-unifi-controller.rsc`.
- **IPv6**: `2a02:a457:f2c0::/64` (subnet 0 of the /48), router at `::1`.
  - **RA only**: SLAAC, managed and other flags off, RDNSS `2a02:a457:f2c0::7`. No
    DHCPv6 server.
  - The /64 must stay subnet 0. AdGuard's `::7` lives in it.

**DNS for clients**: the `dns` jail directly (`.7` / `::7`), not the CARP VIP (`.5` /
`::5`). With one host the VIP only adds a pf redirect hop. It would matter again only if
a second host comes back.

**Inbound, IPv4**: no static port forwards; public services run on the edge host. The
ones to mnemonic and its ingress were dropped from the scripts on 2026-12-25.
**UPnP** (IPv4 only) stays on for gaming consoles and Syncthing: LAN devices open their own
forwards, and the forward chain accepts them through the same
`connection-nat-state=dstnat` rule. Check what's currently open with
`/ip firewall nat print where dynamic`.

**Inbound, IPv6** (no NAT, so the firewall *is* the exposure; default-deny):

| Port | To |
|---|---|
| ICMPv6 | everything |
| 53/udp + 53/tcp | **explicitly dropped** ahead of every allow rule |

The DNS drop is redundant with the final drop rule on purpose. KPN abuse reports came
from IPv6 hosts answering NTP/DNS from the internet, and this rule must survive someone
later adding a broader accept rule.

**Router hardening**:

- The router's own resolver is not open (`allow-remote-requests=no`).
- L2TP/IPsec server off (no users were configured).
- telnet/ftp/api off.
- Input chain drops everything from the WAN except ICMP and the DHCPv6-PD replies.
  This is also what keeps ssh/winbox/www LAN-only: 7.24 deprecated the per-service
  `address=` filter and refuses to set it.
- Back To Home VPN users stay on the LAN list, so `allow-lan` keeps working.

## Cutover runbook

**Before** (UCG still routing):

1. Copy any **DHCP reservations** from the UCG into the RB5009: `/ip dhcp-server lease
   add address=… mac-address=… server=lan`. Reservations don't come along on their own.
2. Upload both `.rsc` files (Winbox → Files, or `scp` to `172.16.0.1`).
3. Run `/import file=rb5009-prestage.rsc verbose=yes`. Check you can still reach the
   RB5009 and that the LAN still works (it should: nothing has changed for it).

**Swap** (expect ~10 minutes without internet):

4. Power off the UCG.
5. Connect KPN's fibre box to `ether1` on the RB5009 (in 2026-10 this was still the
   SFP+ port). Move anything that was plugged into the UCG's LAN ports onto
   the RB5009.
6. Connect over **MAC-Winbox** (it works without any IP), or on `172.16.0.1`.
7. Run `/import file=rb5009-cutover.rsc verbose=yes`, then reconnect on `172.16.3.254`.

**Verify**:

```
/interface pppoe-client monitor pppoe-kpn once   # status=connected, actual-mtu 1500
/ipv6 dhcp-client print detail                   # status=bound, prefix 2a02:a457:f2c0::/48
/ping 9.9.9.9 count=3
/ping 2620:fe::fe count=3
```

From mnemonic, check `netstat -rn -f inet6 | grep default`. The default route should
now point at the RB5009's link-local address. If it still shows the UCG's
(`fe80::1e0b:8bff:fe16:fb9d`), it ages out on its own; `rtsol rge0` forces it now.

From **outside** (phone on mobile data, IPv6 on):

- `https://xs4some.nl` loads, over both IPv4 and IPv6.
- `dig @86.83.157.220 example.com` and `dig @2a02:a457:f2c0::7 example.com` both
  **time out**. That's the abuse-call check.

**If the PPPoE link doesn't come up**:

- Check `/interface print stats where name~"ether1|vlan6"`. **0 rx bytes** means nothing
  arrives from KPN at all: check the cable and `auto-negotiation=yes` on `ether1`.
- `/interface pppoe-client scan vlan6-kpn` empty while rx > 0: KPN may be holding the
  line for the UCG's MAC. Check that `ether1` has it: `1C:0B:8B:16:FB:98`.
- `/tool sniffer quick interface=vlan6-kpn` shows PPPoE discovery in both
  directions when it's healthy.
- Beyond discovery, check `/log print where topics~"pppoe"`.

**Rollback**: power the UCG back on, move the KPN cable back, and in the RB5009:

```
/interface pppoe-client disable pppoe-kpn
/ip dhcp-server disable lan
/ipv6 nd disable [find interface=bridge]
/ip address remove [find address="172.16.3.254/22"]
/ip address add address=172.16.0.1/22 interface=bridge
/interface bridge port add bridge=bridge interface=ether1
```

## Guest WiFi

[`rb5009-guest-vlan.rsc`](rb5009-guest-vlan.rsc) adds an isolated guest network:
tagged VLAN 20, `172.16.20.0/24`, trunked on `ether2`/`ether3` — the two UniFi AP
uplinks (`gongkast`/`ether2`, `wurkplak`/`ether3`, identified via DHCP hostname +
`/interface bridge host print`). Guests get internet only:

- **No LAN reachability at all**, including no internal DNS — DHCP hands out Quad9
  (`9.9.9.9`/`149.112.112.112`) directly, so guests never touch the `dns` jail or
  anything else internal. The existing DNS-redirect hijack
  ([`rb5009-dns-redirect.rsc`](rb5009-dns-redirect.rsc)) doesn't apply either: it
  matches `in-interface=bridge`, and guest traffic's in-interface is `vlan-guest`,
  not `bridge`.
- **IPv4 only.** No IPv6 address or RA on `vlan-guest` — LAN IPv6 has no NAT (the
  firewall is the only thing standing between a host and the internet, see the
  Design section above), so skipping it here avoids a second exposure surface for a
  network that only needs to do basic browsing.
- **Capped at 50Mbit/50Mbit, shared across all guest devices at once** (one
  `/queue simple` on the whole `/24`, not 50M per device).
- A new `GUEST` interface list keeps this fully separate from `LAN`: router
  admin (ssh/winbox/www/api) stays unreachable from guest by omission, the same way
  it's already unreachable from WAN.

**After importing**, create the guest WiFi network in the UniFi controller: VLAN ID
20, SSID `xs4some.guest`, WPA2/3 personal, **Client Device Isolation on** (blocks
guest-to-guest traffic at the AP, which the VLAN/firewall isolation above doesn't
cover since that's all guests on one subnet). Apply it to both APs — no per-AP
port-profile change needed beyond the network's VLAN ID.

**Applied live 2026-10-08**: bridge VLAN 20, `vlan-guest` (`172.16.20.254/24`), the
`guest` DHCP server/pool/network, the `GUEST` interface list, all four firewall rules,
the masquerade rule, and the `guest-cap` simple queue are all confirmed present and
correctly ordered on the router. Still outstanding: the UniFi-side SSID/network
creation above — nothing broadcasts VLAN 20 over the air yet.

## WireGuard

[`rb5009-wireguard.rsc`](rb5009-wireguard.rsc) adds `wg-home`: remote access to the
LAN, terminated on the router so it keeps working while mnemonic is down. It replaces
Tailscale and, once everyone has moved, Back To Home. The design notes are in the
script's header. In short:

- UDP **51820** on the fixed IPv4 `86.83.157.220` and over IPv6.
- Tunnel `172.16.30.0/24` + `2a02:a457:f2c0:30::/64`, router `.254` / `::1`.
- **Split tunnel**: clients route `172.16.0.0/22`, `172.16.30.0/24` and the `/48`
  only. DNS is the dns jail (`.7` / `::7`), so filtering and LAN-only names work.
- `wg-home` is in the `LAN` interface list. `172.16.30.0/24` is added to the Caddy
  `@lan` matchers and AdGuard's `allowed_clients`; the IPv6 range was already covered by
  the `/48`.

**Peers** (one per device, keys generated on the router):

| Peer | IPv4 | IPv6 |
|---|---|---|
| `hendrik-phone` | `172.16.30.2` | `2a02:a457:f2c0:30::2` |
| `hendrik-laptop` | `172.16.30.3` | `2a02:a457:f2c0:30::3` |

Hand a config to a device: run [`wg-client-config.sh`](wg-client-config.sh) `<peer>`
in your own terminal. It writes `<peer>.conf` (mode 600) for the WireGuard app's
import-from-file. For a QR code instead: `qrencode -t ansiutf8 < <peer>.conf`. The file
holds the device's private key, so delete it once imported. Lost device:
`/interface wireguard peers remove [find name=<peer>]`.

**Phones with the AdGuard app**: Android and iOS allow one active VPN, and AdGuard
uses that slot. With WireGuard on, filtering comes from the home dns jail instead;
switch WireGuard off and AdGuard back on when you don't need home.

**Verify** from a phone on mobile data with WireGuard on: `https://grafana.xs4some.nl`
loads (LAN-only, so this proves both DNS and the `@lan` matcher), and
`/interface wireguard peers print` shows a recent `last-handshake`.

**After every device has moved**: revoke Back To Home (the commented lines at the end
of the script). Its client private key was printed to a terminal session on
2026-11-11 (`/ip cloud print` shows it), so `revoked-and-disabled` rather than just
`disabled`.

## Containers

AdGuard Home and Mosquitto move from the `dns` and `mqtt` jails on mnemonic into
containers on the router. DNS and MQTT then keep working when mnemonic is down, and
it's the first step towards not needing mnemonic at all.

- **Storage**: a 2.5" WD USB disk on `usb1` (ext4) holds everything: images, layers,
  config, AdGuard's query log and stats, Mosquitto's persistence. The router's internal
  flash keeps only RouterOS (it's 1 GB of NAND that also holds the OS; constant
  container writes would wear it out). If the disk drops out at random, it's
  underpowered on the one USB port: use a Y-cable or a powered hub.
- **Addresses**: each container has a veth that is a plain port of the LAN bridge, so it
  is just another LAN host. After cutover they hold the jails' addresses
  (`172.16.3.7` / `::7` for AdGuard, `172.16.3.15` / `::15` for Mosquitto), which is
  what DHCP, RA, WireGuard clients and every MQTT client already use. No client
  changes.
- **Config**: [`adguard/AdGuardHome.yaml`](adguard/AdGuardHome.yaml) (derived from the
  jail's; its header lists the differences) and
  [`mosquitto/mosquitto.conf`](mosquitto/mosquitto.conf).
- **Images** are pinned: `adguard/adguardhome:v1.0.2` (since 2026-12-07; the jail ran
  v0.107.79) and `eclipse-mosquitto:2.1.4-alpine` (since 2026-11-27; the jail ran 2.1.2;
  `-alpine` is the base image, the 2.1 series has no other tags). A daily
  check alerts when there are newer ones; see [Updating the images](#updating-the-images).

**Status: cut over 2026-11-12.** The containers hold `.7` / `.15`; the old
mnemonic jails were retired with that host.

### P1 meter (2026-12-01)

The P1 cable is on the router's USB hub. RouterOS sees it as serial port `usb1` (not
the disk's slot of the same name) at 115200 8N1, and `/port remote-access` publishes it
as a raw stream on TCP 7001 (`protocol=rfc2217` is the only accepted value, but
pyserial's RFC 2217 handshake gets rejected, so clients use `socket://`), limited to
`172.16.0.0/22`. The collector is a third container,
`codeberg.org/readefries/p1meter` (public, arm64, built by
[`p1meter/build.sh`](p1meter/build.sh) from this directory's Go source; the binary is
static, so the image is plain Alpine), on veth
`172.16.3.42`, config mounted from `usb1/p1meter` ([`p1meter/p1meter.json`](p1meter/p1meter.json),
no secrets). Applied with [`rb5009-p1meter.rsc`](rb5009-p1meter.rsc). The old
`p1meter` jail is retired. The daily `router_container_images` check watches its
base image (`alpine:3.24.4`, also pinned in the Containerfile). Bump: Containerfile
+ group_vars tag, `p1meter/build.sh push`, then on the router `/container stop p1meter`,
`/container set [find name=p1meter] remote-image=codeberg.org/readefries/p1meter:<new tag>`
(triggers the repull), wait for `download/extract done`, `/container start p1meter`.

### Zigbee2MQTT (2026-12-01)

The ConBee II is on the router's USB hub (serial port `usb2`, 115200 8N1) and published
by `/port remote-access` as RFC 2217 on TCP 7002, limited to `172.16.0.0/22`. To change
the port settings, disable the remote-access entry first (`Cannot change port while in
use`). Unlike the P1 stream, this one needs a real RFC 2217 client: the router drops
anything a client writes until it has announced the COM-PORT option, and doubles every
0xFF byte. Z2M's deconz adapter opens `tcp://` as a raw socket, so the image
(`codeberg.org/readefries/zigbee2mqtt:<upstream>-<date>`, built by
[`zigbee2mqtt/build.sh`](zigbee2mqtt/build.sh) FROM `koenkk/zigbee2mqtt`) adds
[`rfc2217-proxy.js`](zigbee2mqtt/rfc2217-proxy.js), started by its entrypoint, which
listens on `127.0.0.1:7003` and bridges it. Config
([`zigbee2mqtt/configuration.yaml`](zigbee2mqtt/configuration.yaml), no secrets) and
state live in `usb1/zigbee2mqtt` (mounted as `/app/data`); the container runs at
`172.16.3.16` like the jail, so ingress (`zigbee.xs4some.nl`) and MQTT topics are unchanged.
Applied with [`rb5009-zigbee2mqtt.rsc`](rb5009-zigbee2mqtt.rsc); the jail is stopped
(`boot off`). The network (key, PAN ID, channel) lives in the ConBee's flash, so the
container resumed it without re-pairing. Z2M 2.x also writes `coordinator_backup.json`
for deconz, which is the exportable copy of those. The daily image check watches the
upstream `koenkk/zigbee2mqtt` tag; bump it as for p1meter (Containerfile tag, group_vars,
`build.sh push`, `/container set ... remote-image=`).

**Hue bridge retired 2026-12-06:** the six Hue lights (Leeslamp, Hannah, Piter, three
Runner spots in group `Living_room`) and the RWL022 dimmer (`dimmer`) moved from the Hue
bridge "Thús" (172.16.0.84) to this ConBee — deleted on the bridge first, then
factory-reset with permit-join on, so they would not be recaptured by the bridge.
The bridge's CLIP v2 schedules (wake-ups, bedtime offs, sunset−45 min) were ported to the
automations container (`router/automations/automations.json` `schedules`/`scenes`/`dimmer`);
the bridge was then emptied and can be powered off. Lampje shows the z2m devices (and, once
its TODO is done, the `Living_room` group) via its MQTT config.

**Backup:** see [Backups of the container state](#backups-of-the-container-state). The
image's entrypoint keeps `state.json.txt` and `coordinator_backup.json.txt` copies next
to the JSON originals, because RouterOS won't serve `*.json` over SFTP to the backup
user; restoring means dropping the `.txt` suffix.

### Automations (2026-12-01)

The hallway motion light and sunset/sunrise outside light are a
fifth container, `codeberg.org/readefries/automations` (arm64, built by
[`automations/build.sh`](automations/build.sh) from this directory's Go source — a port
of the retired jail's `automations.py`; the zoneinfo database is embedded in the binary
via `time/tzdata`, so the Alpine base needs nothing extra), on veth `172.16.3.44`, config
mounted from `usb1/automations` ([`automations/automations.json`](automations/automations.json),
no secrets). Applied with [`rb5009-automations.rsc`](rb5009-automations.rsc). Stateless,
so not in the backup jobs. It shares the base image and tag with p1meter, so the daily
check watches it through `router_container_images.p1meter`: bump both Containerfiles
together. The `automations` jail is stopped (`boot off`).

A hallway light switched on by hand is left alone by the motion timer and switched off 30 minutes
after it came on (`hallway_max_on_seconds` in `automations.json`; rules in
[`jails/automations/README.md`](../jails/automations/README.md)). Image tag `20261224`.
To deploy a new build: `automations/build.sh push`, then `automations/update.sh` (stops the
container, re-adds it with the newly pinned tag — veth/mounts stay — and starts it; needs LAN ssh
to the router).

### Nest heating schedules (2026-12-19)

The `nest-schedules` container (`codeberg.org/readefries/nest-schedules`, Go, scratch image,
built by `container/build.sh` in [codeberg.org/readefries/nest-schedules](https://codeberg.org/readefries/nest-schedules))
runs the Nest thermostat's schedules through Google's SDM API, on veth `172.16.3.45`, config and
OAuth tokens mounted from `usb1/nest-schedules` ([`nest-schedules/config.example.json`](nest-schedules/config.example.json);
secrets). Applied with [`nest-schedules/rb5009-nest-schedules.rsc`](nest-schedules/rb5009-nest-schedules.rsc).
Fronted by Caddy as `nest.xs4some.nl` (`linux/caddy/Caddyfile`, `@lan` guard, `reverse_proxy
172.16.3.45:8080`), with the AdGuard rewrite to `172.16.3.50` in
[`adguard/AdGuardHome.yaml`](adguard/AdGuardHome.yaml). Image tag `20261219`; updates via
`nest-schedules/update.sh` on the router.

### Solar (Envoy) (2026-12-02)

The Enphase Envoy (IQ Gateway, `172.16.0.83`, static lease, firmware D8, not metered: 10 microinverters,
no CTs) is read by an eighth container, `codeberg.org/readefries/envoy` ([`envoy/`](envoy/), applied with
[`rb5009-envoy.rsc`](rb5009-envoy.rsc)), at `172.16.3.47`. Standard library plus paho; it polls
`/api/v1/production` and `/api/v1/production/inverters` every minute with an Entrez **owner token**
(`usb1/envoy/token`, a year; `ENVOY_TOKEN` in `.env.secrets`) and publishes retained JSON to Mosquitto:
`envoy/state` (watts_now, wh_today, wh_7days, wh_lifetime, inverters_total/reporting, last_report,
token_days_left) and `envoy/inverter/<serial>`. Telegraf in the metrics jail has two `mqtt_consumer`s for
them (`envoy_*`, `envoy_inverter_*{serial}`); the dashboard is `jails/metrics/files/dashboards/solar.json`
("Solar": production, grid and an *estimated* house consumption = production + P1 net import, per-panel
output, energy per day). The inverters report about every 5 minutes, so the series are stepped; at night
everything reads 0. ntfy alerts: token within 30 days of expiry (daily), token rejected (401), gateway
unreachable for 10 polls. A new token: entrez.enphaseenergy.com, replace `usb1/envoy/token` (no restart
needed, it is read every poll). The Envoy is on the main LAN, so the edge can't reach it: that is why the
collector runs on the router.

### Backups of the container state

The router backs itself up to Filen with a sixth container, `codeberg.org/readefries/router-backup`
(`rclone/rclone` plus [`backup/backup.sh`](backup/backup.sh), run by crond; built by
[`backup/build.sh`](backup/build.sh); applied with [`rb5009-backup.rsc`](rb5009-backup.rsc)). It
mounts `usb1/zigbee2mqtt`, `usb1/adguard/conf` and `usb1/mosquitto/data` **read-only** and, every night at
01:00 UTC, tars each, uploads `backup-<timestamp>.tar.gz` to `filen:/backups/<name>/` (the same folders
the backup jail used, so the history continues) and prunes after 30 days. Jobs are in
[`backup/jobs.conf`](backup/jobs.conf). The AdGuard `work/` dir (querylog, stats, filter lists) is left out
on purpose; the p1meter and automations containers have no state (their config is in this repo).
It runs one backup at first start (when `usb1/backup/status` is empty) and `backup.sh now` runs one on demand.

Credentials: `usb1/backup/config/rclone.conf` (the `filen` remote with already-obscured credentials; copy it
from the old backup jail or render it with `rclone obscure` from the vault's `filen_*`) and `ntfy-topic`
sit on the USB disk, whose SMB/media sharing must stay off. They are not in the image or the repo.

Monitoring, in two places: the container sends an ntfy alert itself when a job fails (with the reason in
`/log print where topics~"container"`), and the router script `backup-check`
([`rb5009-backup-check.rsc`](rb5009-backup-check.rsc), scheduler 08:15) alerts when a job's heartbeat in
`usb1/backup/status/<name>.ok` was not written today, which also catches a stopped container or a lost
disk. Keep the job names in the script in step with `jobs.conf`. Restore: download the archive from Filen,
unpack it into `usb1/<dir>` (scp as admin) and start the container. The base image `rclone/rclone` is
watched by the daily image check. Z2M's `*.json.txt` copies are a leftover from the earlier SFTP-based
backup (RouterOS refuses `*.json` over SFTP without the `sensitive` policy) and are harmless; the loop
in its entrypoint can go at the next Z2M bump.

### Shell on the network (2026-12-02)

A seventh container, `codeberg.org/readefries/router-shell` (Alpine + sshd + the usual tools,
[`shell/`](shell/), applied with [`rb5009-shell.rsc`](rb5009-shell.rsc)), at `172.16.3.46`, so
there is a way into the LAN that depends on no other host (`ssh router` used to jump through
mnemonic). Key-only login for the user `readefries` (`usb1/shell/config/authorized_keys`, the
sshd host key is generated next to it on first start), no password, no root login; `doas` gives
root inside the container. Tools: bash, tmux, curl, jq, dig, mosquitto_pub/sub, nc, mtr, iperf3,
nmap, rsync, tcpdump, ping, telnet.

```
ssh readefries@172.16.3.46                              # a shell, from the LAN or over WireGuard
ssh -J readefries@172.16.3.46 admin@172.16.3.254        # the router, key stays on your machine
ssh -J readefries@172.16.3.46 readefries@172.16.0.8     # any other host in the network
```

It sits on the LAN with its own address, so it reaches everything the LAN reaches, including the
edge's jails over wg-edge: the key opens the network, treat it that way. The edge VPS itself can't
reach it (a forward rule in the script drops wg-edge -> `.46`). The router only allows ssh from the LAN
`/22`, so this container is also the way to the router CLI from WireGuard (`172.16.30.0/24` is not
allowed to ssh to the router directly). The Alpine tag is in `router_container_images.shell`; to
update: bump the Containerfile, `shell/build.sh push`, `/container set shell remote-image=...`.
Found while building it: sshd refuses a home directory that is group/other-writable, which is how
RouterOS creates mounted directories, so the entrypoint sets the mode.

### Edge services on a LAN address (2026-12-02)

The edge's jails are in `10.20.0.0/24`, and a phone on mobile data has a carrier address like
`10.180.x.x/8` whose on-link route covers all of `10.0.0.0/8`: it sent traffic for `10.20.0.11`
out over cellular, even on wifi (the Jolla's Immich app timed out until the modem was off;
confirmed with the interface counters and by the route vanishing in airplane mode). So AdGuard
answers **`172.16.3.50`** for the edge-hosted LAN names (byld, syncthing, zigbee, unifi, dns,
grafana, vaultwarden), a /32 on the router's bridge that [`rb5009-edge-vip.rsc`](rb5009-edge-vip.rsc)
dst-nats (tcp 80/443, udp 443) to the Debian edge ingress `172.16.31.1` over wg-edge. No masquerade:
Caddy still sees the client's own address, so the `@lan` guards work. A new edge-hosted name
needs its AdGuard rewrite pointed at `172.16.3.50`, not the edge's host address. Direct use of `172.16.31.1` from the
router, shell container and WireGuard clients still works; regenerated client configs
include `172.16.31.0/24` so Syncthing can use `172.16.31.1:22000` from anywhere over
WireGuard.

### DoT: dropped (2026-11-12)

The jail served DoT (853, also forwarded from the WAN) with Caddy's `dns.xs4some.nl`
cert. The container has no cert and `tls.enabled` is off, so DoT is gone; WireGuard
covers being away from home. The WAN 853 NAT rule and the `::5:853` forward rule were
removed. Plain DNS and DoH keep working: Caddy proxies `/dns-query` (and, LAN-only, the
admin UI) to `.7:3000`, and `dns.xs4some.nl` rewrites to Caddy (`.5`) on the LAN like
every other name, because the container serves plain HTTP only, not HTTPS on `.7:443`
as the jail did.

### Runbook (needs someone at home for steps 1–2)

1. **Device-mode** (the `container` package is installed already):
   `/system device-mode update container=yes`, then press the button on the router (or
   cold power cycle) within the time it shows. Check: `/system device-mode print` shows
   `container: yes`.
2. **Disk**: plug in the WD drive. `/disk print` must show it as `usb1` with its size.
   Wipes it: `/disk format usb1 file-system=ext4 label=containers`. RouterOS turns on
   SMB (as `guest`, no password) and media sharing for a new disk; switch both off, or
   the container data (AdGuard config, querylog) is readable from the whole LAN:
   `/disk set usb1 smb-sharing=no media-sharing=no`. Then create the config dirs:
   ```
   /file add name=usb1/adguard/conf type=directory
   /file add name=usb1/adguard/work type=directory
   /file add name=usb1/mosquitto/config type=directory
   /file add name=usb1/mosquitto/data type=directory
   ```
3. **Upload** the config and scripts (from the repo root; `router` goes via mnemonic):
   ```
   scp router/adguard/AdGuardHome.yaml router:usb1/adguard/conf/AdGuardHome.yaml
   scp router/mosquitto/mosquitto.conf router:usb1/mosquitto/config/mosquitto.conf
   scp router/rb5009-containers*.rsc router:
   ```
4. **Staging deploy**: `/import file=rb5009-containers.rsc verbose=yes`. Wait until
   `/container print` shows both `stopped` (pulled and extracted), then
   `/container start adguard,mosquitto`. Logs: `/log print where topics~"container"`.
5. **Test on the staging addresses** while the jails still serve everyone:
   - `dig @172.16.3.40 codeberg.org` and `dig @2a02:a457:f2c0::40 codeberg.org` answer.
   - A blocklisted name returns `0.0.0.0`, and a rewrite works:
     `dig @172.16.3.40 grafana.xs4some.nl` gives `172.16.3.5`.
   - From WireGuard, `dig @172.16.3.40 codeberg.org` answers (proves `allowed_clients`).
   - `mosquitto_sub -h 172.16.3.41 -t '#' -C 1` connects (from the `mqtt` jail:
     `sudo jexec mqtt mosquitto_sub ...`).
   - `/container print` memory; `/system resource print` free memory and CPU.
6. **Cutover** (a few seconds without DNS and MQTT). On mnemonic:
   ```
   sudo bastille stop dns && sudo bastille config dns set boot off
   sudo bastille stop mqtt && sudo bastille config mqtt set boot off
   ```
   `boot off` matters: otherwise a mnemonic reboot brings the jails back and two hosts
   claim `.7` / `.15`. Then on the router:
   `/import file=rb5009-containers-cutover.rsc verbose=yes`.
7. **Verify**: `dig @172.16.3.7` and `@2a02:a457:f2c0::7` from LAN and WireGuard,
   `curl https://dns.xs4some.nl/dns-query?name=codeberg.org` (DoH via Caddy), MQTT
   clients reconnected: zigbee2mqtt's frontend shows the bridge online, Grafana's
   energy dashboard gets fresh P1 data, and the doorbell publishes on a press.
   `check-jails` sends one urgent alert for the stopped jails; expected until the repo
   cleanup below.
8. **Rollback**, if needed: `/import file=rb5009-containers-rollback.rsc verbose=yes`
   on the router, then on mnemonic `bastille config dns set boot on`,
   `bastille start dns` (and the same for `mqtt`).

### Updating the images

The images are pinned, never `latest`. A new AdGuard can rewrite `AdGuardHome.yaml` to
a newer schema on its first start, and an older AdGuard won't start on that file
again, so updates happen when someone is watching, not overnight.

**Knowing there is one**: `check-router-images.sh` on mnemonic (`alerting` role, daily
at 09:15) compares `router_container_images` in
`jails/host-config/ansible/group_vars/all/vars.yaml` with Docker Hub. It sends one
ntfy alert per new release, naming the newest patch release in the pinned series and,
if there is one, a newer series. A patch release is the usual bump. For a new series
(AdGuard v0.107 → v1.0), read the release notes for config changes first. The check
never queries the router, so the group_vars value has to match what it really runs.

**Bumping** works remotely, but not through WireGuard: its clients use AdGuard as
their DNS, so with AdGuard down the tunnel looks dead (2026-11-20). Go in
through the shell container, which needs no DNS (and works from WireGuard):
`ssh -J readefries@172.16.3.46 admin@172.16.3.254`. (Before 2026-12-02 this went through
mnemonic, which `ssh router` still does if your ssh config says so.)
Expect under a minute without DNS (AdGuard) or MQTT (Mosquitto).

1. Read the release notes ([AdGuard Home](https://github.com/AdguardTeam/AdGuardHome/releases),
   [Mosquitto](https://mosquitto.org/ChangeLog.txt)).
2. Check that `/ip dns print` on the router lists an upstream (Quad9), not `.7`.
   Otherwise the router can't resolve the registry to pull from while AdGuard is down.
3. AdGuard only: save the live config, which is the rollback copy if the new version
   migrates it: `scp router:usb1/adguard/conf/AdGuardHome.yaml AdGuardHome.yaml.pre-bump`.
4. On the router, switch the image in place (RouterOS 7.25.1: changing `remote-image`
   triggers a repull into the same root-dir; config and data are on the `usb1` mounts
   and aren't touched):
   ```
   /container stop adguard
   /container set [find name=adguard] remote-image=adguard/adguardhome:<new tag>
   ```
   It does **not** start again by itself. Watch `/log print where topics~"container"`
   for `download/extract done` (a few seconds), then `/container start adguard` right
   away; DNS is down until you do. On 2026-11-20 it took 12 minutes because nobody
   started it. For Mosquitto, the same with `mosquitto`.
5. Verify. AdGuard: `dig @172.16.3.7 codeberg.org` and `@2a02:a457:f2c0::7`, a
   blocklisted name returns `0.0.0.0`, and
   `curl https://dns.xs4some.nl/dns-query?name=codeberg.org` works (DoH). The web UI's
   footer shows the version. Mosquitto: zigbee2mqtt's bridge is online
   (`check-zigbee2mqtt` alerts otherwise) and P1 data reaches Grafana.
6. AdGuard only: if `schema_version` in the live file changed, bring the migration back
   into `adguard/AdGuardHome.yaml`. AdGuard drops comments when it rewrites the file,
   so merge the changes in rather than copying over the repo's commented version, and
   update the header's version and schema lines.
7. Bump the tag in all three places: `rb5009-containers.rsc`, `router_container_images`
   in group_vars, and the **Images** line above. Then run `--tags alerting` so the check
   knows, and commit.

**Rollback**: the same stop, set and start with the old tag. For AdGuard, put the saved
config back after the stop:
`scp AdGuardHome.yaml.pre-bump router:usb1/adguard/conf/AdGuardHome.yaml`.

### After a few quiet days: repo cleanup

- Remove the `dns`, `dns-pf-redirect` and `mqtt` roles/plays, `jails/dns/`,
  `jails/mqtt/`, their template-sync entries in `bastille-install`, `dns_jail_ip*` /
  `mqtt_jail_ip` (keep the values where other roles use them: Caddy's DoH upstream and
  every MQTT client still point at `.7` / `.15`), and the Caddy cert nullfs mount.
- Done on cutover day: mnemonic is out of `dns_hosts` / `mqtt_hosts` (so check-jails
  no longer expects the jails and a full `site.yaml` run can't start them again), and
  `check-zigbee2mqtt.sh` uses `mosquitto_sub` on the host instead of the `mqtt` jail.
- On mnemonic: `bastille destroy dns`, `bastille destroy mqtt`, and drop the pf rdr
  for `.5:53` / `.5:853` (the `dns-pf-redirect` role; it points at the container now
  and nothing uses it — DHCP and RA hand out `.7` / `::7`).
- `rb5009-dns-redirect.rsc`: comments say "dns jail"; the target address (`.7`) stays.

## Open items

- Update channel is **stable** (checked 2026-11-12; WinBox/WebFig: System → Packages →
  Check For Updates). Now that the router runs containers, its kernel is their
  isolation boundary, so install stable updates promptly, then
  `/system routerboard upgrade` + a second reboot for the matching firmware.
- The bridge's `vlan-filtering=yes` is no longer unused once the guest VLAN rsc is
  applied — see "Guest WiFi" above. (Its one bridge-vlan row before that was just the
  dynamic, pvid-driven VLAN 1 entry covering untagged traffic; there were no other
  static rows despite what an earlier version of this note said.)
