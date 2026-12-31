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
| [`rb5009-ddns.rsc`](rb5009-ddns.rsc) | **Applied 2026-12-25.** Updates `mnemonic.xs4some.nl` at deSEC when the WAN gets an address. Needs a deSEC token on the router. |
| [`rb5009-wan-ziggo.rsc`](rb5009-wan-ziggo.rsc) | **Not run yet.** Moves the WAN from KPN to Ziggo — see "Move to Ziggo" below. |
| [`rb5009-dns-redirect.rsc`](rb5009-dns-redirect.rsc) | After the cutover. Sends plain DNS to Google (`8.8.8.8`, `8.8.4.4` and their IPv6 addresses) to AdGuard. Add more resolvers via the `hijacked-dns` address lists. |
| [`rb5009-guest-vlan.rsc`](rb5009-guest-vlan.rsc) | Any time after the cutover. Adds the isolated guest WiFi VLAN — see "Guest WiFi" below. |
| [`rb5009-wireguard.rsc`](rb5009-wireguard.rsc) | Any time after the cutover. WireGuard remote access (`wg-home`) — see "WireGuard" below. |
| [`rb5009-wireguard-edge.rsc`](rb5009-wireguard-edge.rsc) | Site-to-site WireGuard (`wg-edge`) to the edge VPS. Its own interface, in no interface list: the edge may only reach the services on the router, LAN/WireGuard may reach the edge. Header has the design. |
| [`rb5009-netwatch.rsc`](rb5009-netwatch.rsc) | **Applied 2026-11-12.** Router-side ntfy alerts when the edge VPS, DNS (the adguard container) or Caddy on the edge stops answering — the one alert path that doesn't run on the edge. Fill in `<NTFY_TOPIC>` first. |
| [`rb5009-containers.rsc`](rb5009-containers.rsc) | AdGuard Home + Mosquitto as containers on the router — see "Containers" below. |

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
3. Import the other scripts from the table that are in use, not
   `rb5009-wan-ether1.rsc`: that was a one-off move. `rb5009-wan-ziggo.rsc` only once the
   WAN is Ziggo.

Not in any script: the admin password and SSH keys, NTP servers, static DHCP leases, and
the `limit-200mbit-upload` queue.
The WireGuard scripts generate new keys, so the phone, laptop and edge need them too.

## Design

**WAN**: KPN FTTH at 1G. A KPN fibre box connects by copper to `ether1` (a 2.5G port),
which stays on autonegotiation with PoE off. The SFP+ cage is unused; it held the WAN on
an S-RJ01 module until `rb5009-wan-ether1.rsc`. PPPoE on VLAN 6 with baby jumbo
frames: port MTU 1512, VLAN 1508, PPPoE 1500, so there's no 1492 MSS penalty. MSS
clamping is there only as a fallback. IPv4 `86.83.157.220`, not guaranteed. IPv6 `/48`
(`2a02:a457:f2c0::/48`) via DHCPv6 prefix delegation. This is the only DHCPv6 in the
setup, and it's WAN-side.

**LAN**: one flat untagged `172.16.0.0/22` on the bridge, no VLANs.

- **Gateway**: `172.16.3.254`.
- **DHCP**: the bottom `/23`, minus `.0.1–.0.19` and `.0.244`, kept free for static addresses.
  DNS `172.16.3.7`, option 43 → UniFi controller `172.16.31.1`; the temporary
  `10.20.0.22:8080` DNAT bridge is managed by
  `rb5009-unifi-controller.rsc`.
- **IPv6**: two prefixes, router at `::1` in both.
  - `fd6d:b845:4ec3::/64`, from our own ULA `fd6d:b845:4ec3::/48`. Never changes with the
    provider; the containers' addresses and AdGuard's `::7` live in it. The firewall
    refuses it towards the internet.
  - `2a02:a457:f2c0::/64` (subnet 0 of KPN's /48), for internet access only.
  - **RA only**: SLAAC, managed and other flags off, RDNSS `fd6d:b845:4ec3::7`. No
    DHCPv6 server. Prefixes are valid for 2 hours (preferred 1), so clients drop an old
    provider prefix soon.

**DNS for clients**: AdGuard, a container on the router (`.7` / `::7`).

**Inbound, IPv4**: no static port forwards; public services run on the edge host.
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

On a LAN host, check `ip -6 route show default`. It should point at the RB5009's
link-local address. An old one of the UCG ages out on its own.

From **outside** (phone on mobile data, IPv6 on):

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
  (`9.9.9.9`/`149.112.112.112`) directly, so guests never touch AdGuard or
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
LAN, terminated on the router so it depends on no other host. It replaces
Tailscale and, once everyone has moved, Back To Home. The design notes are in the
script's header. In short:

- UDP **51820** on `mnemonic.xs4some.nl`. The router updates that name at deSEC itself
  ([`rb5009-ddns.rsc`](rb5009-ddns.rsc)), so a new home address needs no new configs.
- Tunnel `172.16.30.0/24` + `fd6d:b845:4ec3:30::/64`, router `.254` / `::1`.
- **Split tunnel**: clients route `172.16.0.0/22`, `172.16.30.0/24`,
  `172.16.31.0/24` and the ULA `/48` only. DNS is AdGuard (`.7` / `::7`), so filtering and LAN-only names work.
- `wg-home` is in the `LAN` interface list. `172.16.30.0/24` is added to the Caddy
  `@lan` matchers and AdGuard's `allowed_clients`; the IPv6 range is covered there by
  the ULA `/48`.

**Peers** (one per device, keys generated on the router):

| Peer | IPv4 | IPv6 |
|---|---|---|
| `hendrik-phone` | `172.16.30.2` | `fd6d:b845:4ec3:30::2` |
| `hendrik-laptop` | `172.16.30.3` | `fd6d:b845:4ec3:30::3` |

Hand a config to a device: run [`wg-client-config.sh`](wg-client-config.sh) `<peer>`
in your own terminal. It writes `<peer>.conf` (mode 600) for the WireGuard app's
import-from-file. For a QR code instead: `qrencode -t ansiutf8 < <peer>.conf`. The file
holds the device's private key, so delete it once imported. Lost device:
`/interface wireguard peers remove [find name=<peer>]`.

**Preshared keys**: WireGuard's key exchange isn't post-quantum, so give every peer a
preshared key as well; recorded traffic then stays protected. `edge` and `hendrik-laptop` have
one since 2026-12-31. Set it on the peer, then hand the device its config again (it can't
connect until it has the new one):

```
ssh -J readefries@172.16.3.46 admin@172.16.3.254 \
  "/interface wireguard peers set [find name=<peer>] preshared-key=\"$(openssl rand -base64 32)\""
```

**Phones with the AdGuard app**: Android and iOS allow one active VPN, and AdGuard
uses that slot. With WireGuard on, filtering comes from AdGuard at home instead;
switch WireGuard off and AdGuard back on when you don't need home.

**Verify** from a phone on mobile data with WireGuard on: `https://grafana.xs4some.nl`
loads (LAN-only, so this proves both DNS and the `@lan` matcher), and
`/interface wireguard peers print` shows a recent `last-handshake`.

**After every device has moved**: revoke Back To Home (the commented lines at the end
of the script). Its client private key was printed to a terminal session on
2026-11-11 (`/ip cloud print` shows it), so `revoked-and-disabled` rather than just
`disabled`.

## Move to Ziggo

Ziggo gives DHCP on an untagged port, no fixed IPv4 and a `/56` by prefix delegation, also
with the modem in bridge mode. Everything internal is already independent of the provider
(the ULA, the outgoing `wg-edge`, `mnemonic.xs4some.nl`). What is left for the day itself:

1. Put the modem in bridge mode. Check it hands out a public IPv4 (not `100.64.0.0/10`):
   behind CGNAT `wg-home` is only reachable over IPv6.
2. `rb5009-ddns.rsc` is applied and has worked on KPN. Make a backup on Filen, and upload `rb5009-wan-ziggo.rsc`.
3. From the LAN: `/import file=rb5009-wan-ziggo.rsc verbose=yes`. Then move `ether1` from
   KPN's box to the modem. Restart the modem if there is no lease: it can stick to the first
   MAC address it saw.
4. Verify:
   - `/ip dhcp-client print` and `/ipv6 dhcp-client print`: bound, a `/56`.
   - `/log print where message~"ddns"`: updated; `dig mnemonic.xs4some.nl` gives the new address.
   - `/interface wireguard peers print`: `edge` has a recent handshake.
   - From a LAN host: `ping 9.9.9.9`, `ping 2620:fe::fe`.
   - From outside: `dig @<new IPv4> example.com` times out, and `wg-home` connects.
5. Remove `2a02:a457:f2c0::/48` from `allowed_clients` in the live AdGuard config and in
   [`adguard/AdGuardHome.yaml`](adguard/AdGuardHome.yaml), with the container stopped.
6. In `linux/grafana/dashboards/router.json`, replace `pppoe-kpn` with `ether1` and deploy.
7. Adjust the two 200 Mbit queues to the new speed.
8. Once it is stable: fold the Ziggo setup into `rb5009-prestage.rsc` and
   `rb5009-cutover.rsc`, and remove the disabled KPN interfaces.

## Containers

AdGuard Home, Mosquitto and a few small services run as containers on the router, so DNS
and MQTT depend on no other host.

- **Storage**: a 2.5" WD USB disk on `usb1` (ext4) holds everything: images, layers,
  config, AdGuard's query log and stats, Mosquitto's persistence. The router's internal
  flash keeps only RouterOS (it's 1 GB of NAND that also holds the OS; constant
  container writes would wear it out). If the disk drops out at random, it's
  underpowered on the one USB port: use a Y-cable or a powered hub.
- **Addresses**: each container has a veth that is a plain port of the LAN bridge, so it
  is just another LAN host. AdGuard has `172.16.3.7` / `::7` and Mosquitto
  `172.16.3.15` / `::15`: what DHCP, RA, WireGuard clients and every MQTT client use.
- **Config**: [`adguard/AdGuardHome.yaml`](adguard/AdGuardHome.yaml) (its
  header explains the choices) and
  [`mosquitto/mosquitto.conf`](mosquitto/mosquitto.conf).
- **Lampje away from home**: Mosquitto also listens on 9001 (MQTT over WebSocket), where
  [`mosquitto/remote.acl`](mosquitto/remote.acl) only allows seeing and switching the Zigbee
  devices. Caddy on the edge passes `ljocht.readefries.nl` on to it, for the phone's client
  certificate only (`ansible/client-cert.sh`). At home the app uses 1883 directly, so the lights
  don't need the internet.
- **Images** are pinned: `adguard/adguardhome:v1.0.3` (since 2026-12-25) and `eclipse-mosquitto:2.1.4-alpine` (since 2026-11-27;
  `-alpine` is the base image, the 2.1 series has no other tags). A daily
  check alerts when there are newer ones; see [Updating the images](#updating-the-images).

**Live since 2026-11-12.**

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
no secrets). Applied with [`rb5009-p1meter.rsc`](rb5009-p1meter.rsc). The
daily `router_container_images` check watches its base image (`alpine:3.25.1`, also pinned in the Containerfile). Bump: Containerfile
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
`172.16.3.16`, where Caddy proxies `zigbee.xs4some.nl` to.
Applied with [`rb5009-zigbee2mqtt.rsc`](rb5009-zigbee2mqtt.rsc). The network
(key, PAN ID, channel) lives in the ConBee's flash, so a new container resumes it without
re-pairing. Z2M 2.x also writes `coordinator_backup.json`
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
[`automations/build.sh`](automations/build.sh) from this directory's Go source; the zoneinfo database is embedded in the binary
via `time/tzdata`, so the Alpine base needs nothing extra), on veth `172.16.3.44`, config
mounted from `usb1/automations` ([`automations/automations.json`](automations/automations.json),
no secrets). Applied with [`rb5009-automations.rsc`](rb5009-automations.rsc). Stateless,
so not in the backup jobs. It shares the base image and tag with p1meter, so the daily
check watches it through `router_container_images.alpine`: bump the Containerfiles
together.

A hallway light switched on by hand is left alone by the motion timer and switched off 30 minutes
after it came on (`hallway_max_on_seconds` in `automations.json`; rules in
[`automations/README.md`](automations/README.md)). Image tag `20261225`.
To deploy a new build: `automations/build.sh push`, then `automations/update.sh` (stops the
container, re-adds it with the newly pinned tag — veth/mounts stay — and starts it; needs LAN ssh
to the router).

### Nest heating schedules (2026-12-19)

The `nest-schedules` container (`codeberg.org/readefries/nest-schedules`, Go, scratch image,
built by `container/build.sh` in [codeberg.org/readefries/nest-schedules](https://codeberg.org/readefries/nest-schedules))
runs the Nest thermostat's schedules through Google's SDM API, on veth `172.16.3.45`, config and
OAuth tokens mounted from `usb1/nest-schedules` ([`nest-schedules/config.example.json`](nest-schedules/config.example.json);
secrets). Applied with [`nest-schedules/rb5009-nest-schedules.rsc`](nest-schedules/rb5009-nest-schedules.rsc).
Fronted by Caddy as `nest.xs4some.nl` (`linux/caddy/Caddyfile`, LAN or a listed
client certificate, `reverse_proxy 172.16.3.45:8080`), with the AdGuard rewrite to `172.16.3.50` in
[`adguard/AdGuardHome.yaml`](adguard/AdGuardHome.yaml). Image tag `20261230`; updates via
`nest-schedules/update.sh` on the router. Nest Control on the phone does everything through this
service; only the service talks to Google.
`morning` and `evening` have `preheat`: their time is when the room should be warm, and the service
learns how early to start (`GET /heating` shows it). The app edits the live config on the router;
`nest_schedules_schedules` in the Ansible vars is a copy, so update it before rendering a new config.

### Solar (Envoy) (2026-12-02)

The Enphase Envoy (IQ Gateway, `172.16.0.83`, static lease, firmware D8, not metered: 10 microinverters,
no CTs) is read by an eighth container, `codeberg.org/readefries/envoy` ([`envoy/`](envoy/), applied with
[`rb5009-envoy.rsc`](rb5009-envoy.rsc)), at `172.16.3.47`. A static Go binary on the same
Alpine image and tag as p1meter (bump the Containerfiles together); it polls
`/api/v1/production` and `/api/v1/production/inverters` every minute with an Entrez **owner token**
(`usb1/envoy/token`, a year; `ENVOY_TOKEN` in `.env.secrets`) and publishes retained JSON to Mosquitto:
`envoy/state` (watts_now, wh_today, wh_7days, wh_lifetime, inverters_total/reporting, last_report,
token_days_left) and `envoy/inverter/<serial>`. Telegraf on the edge has two `mqtt_consumer`s for
them (`envoy_*`, `envoy_inverter_*{serial}`); the dashboard is `linux/grafana/dashboards/solar.json`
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
01:00 UTC, tars each, uploads `backup-<timestamp>.tar.gz` to `filen:/backups/<name>/` and prunes after 30 days. Jobs are in
[`backup/jobs.conf`](backup/jobs.conf). The AdGuard `work/` dir (querylog, stats, filter lists) is left out
on purpose; the p1meter and automations containers have no state (their config is in this repo).
It runs one backup at first start (when `usb1/backup/status` is empty) and `backup.sh now` runs one on demand.

Credentials: `usb1/backup/config/rclone.conf` (the `filen` remote with already-obscured credentials; render
it with `rclone obscure` from the vault's `filen_*`) and `ntfy-topic`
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
there is a way into the LAN that depends on no other host. Key-only login for the user `readefries` (`usb1/shell/config/authorized_keys`, the
sshd host key is generated next to it on first start), no password, no root login; `doas` gives
root inside the container. Tools: bash, tmux, curl, jq, dig, mosquitto_pub/sub, nc, mtr, iperf3,
nmap, rsync, tcpdump, ping, telnet.

```
ssh readefries@172.16.3.46                              # a shell, from the LAN or over WireGuard
ssh -J readefries@172.16.3.46 admin@172.16.3.254        # the router, key stays on your machine
ssh -J readefries@172.16.3.46 debian@172.16.31.1        # the edge, or any other host in the network
```

It sits on the LAN with its own address, so it reaches everything the LAN reaches, including the
edge over wg-edge: the key opens the network, treat it that way. The edge VPS itself can't
reach it (a forward rule in the script drops wg-edge -> `.46`). The router only allows ssh from the LAN
`/22`, so this container is also the way to the router CLI from WireGuard (`172.16.30.0/24` is not
allowed to ssh to the router directly). The Alpine tag is in `router_container_images.alpine`; to
update: bump the Containerfile, `shell/build.sh push`, `/container set shell remote-image=...`.
Found while building it: sshd refuses a home directory that is group/other-writable, which is how
RouterOS creates mounted directories, so the entrypoint sets the mode.

Since 2026-12-31 the shell and the edge only take the hybrid post-quantum key type
`ssh-mldsa44-ed25519`, for the login key and the host key, so clients need OpenSSH 10.6 or later.
Fedora leaves the type out of its client policy; allow it in
`/etc/ssh/ssh_config.d/10-mldsa44.conf` with `PubkeyAcceptedAlgorithms +ssh-mldsa44-ed25519`
(not in `~/.ssh/config`: distroboxes share that file and an older ssh refuses to run with it).
The router itself still has the Ed25519 key for `admin`.

If the shell is down, the router also takes ssh straight from the LAN, but a laptop with WireGuard up
sends that through the tunnel, which the router refuses. Turn WireGuard off, or use the LAN IPv6
address: `ssh -B <wifi interface> admin@fd6d:b845:4ec3::1`.

### Edge services on a LAN address (2026-12-02)

The edge's services used to be in `10.20.0.0/24`, and a phone on mobile data has a carrier address like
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

### DoT and DoH

There is no certificate on the router, so AdGuard serves no DoT; WireGuard covers being
away from home. Plain DNS works, and Caddy on the edge proxies DoH (`/dns-query`) and the
admin UI at `dns.xs4some.nl` to `.7:3000`, for the LAN and WireGuard only.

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
3. **Upload** the config and script (from the repo root):
   ```
   scp router/adguard/AdGuardHome.yaml admin@172.16.3.254:usb1/adguard/conf/AdGuardHome.yaml
   scp router/mosquitto/mosquitto.conf router/mosquitto/remote.acl admin@172.16.3.254:usb1/mosquitto/config/
   scp router/rb5009-containers.rsc admin@172.16.3.254:
   ```
4. **Deploy**: `/import file=rb5009-containers.rsc verbose=yes`. Wait until
   `/container print` shows both `stopped` (pulled and extracted), then
   `/container start adguard,mosquitto`. Logs: `/log print where topics~"container"`.
5. **Verify**, from the LAN and WireGuard:
   - `dig @172.16.3.7 codeberg.org` and `dig @fd6d:b845:4ec3::7 codeberg.org` answer.
   - A blocklisted name returns `0.0.0.0`, and a rewrite works:
     `dig @172.16.3.7 grafana.xs4some.nl` gives `172.16.3.50`.
   - `curl https://dns.xs4some.nl/dns-query?name=codeberg.org` (DoH via Caddy).
   - `mosquitto_sub -h 172.16.3.15 -t '#' -C 1` connects, zigbee2mqtt's frontend shows
     the bridge online, and Grafana's energy dashboard gets fresh P1 data.
   - `/container print` memory; `/system resource print` free memory and CPU.

### Updating the images

The images are pinned, never `latest`. A new AdGuard can rewrite `AdGuardHome.yaml` to
a newer schema on its first start, and an older AdGuard won't start on that file
again, so updates happen when someone is watching, not overnight.

**Knowing there is one**: `homelab-router-images.timer` on the edge (daily, 09:15; `router-check`
in `linux/scripts/image-update.py`) compares `router_container_images` in
`ansible/group_vars/all/vars.yaml` with the registries and reports each new release once on
ntfy: the newest patch release in the pinned series and, if there is one, a newer series. A
patch release is the usual bump. For a new series, read the release notes for config changes
first. The check never asks the router, so keep group_vars equal to what it really runs.
See what is available now, on the edge:
`python3 ~/homelab/linux/scripts/image-update.py router-check --dry-run`.

**Bumping** works remotely, but not through WireGuard: its clients use AdGuard as
their DNS, so with AdGuard down the tunnel looks dead (2026-11-20). Go in
through the shell container, which needs no DNS (and works from WireGuard):
`ssh -J readefries@172.16.3.46 admin@172.16.3.254`.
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
5. Verify. AdGuard: `dig @172.16.3.7 codeberg.org` and `@fd6d:b845:4ec3::7`, a
   blocklisted name returns `0.0.0.0`, and
   `curl https://dns.xs4some.nl/dns-query?name=codeberg.org` works (DoH). The web UI's
   footer shows the version. Mosquitto: zigbee2mqtt's bridge is online
   and P1 data reaches Grafana.
6. AdGuard only: if `schema_version` in the live file changed, bring the migration back
   into `adguard/AdGuardHome.yaml`. AdGuard drops comments when it rewrites the file,
   so merge the changes in rather than copying over the repo's commented version, and
   update the header's version and schema lines.
7. Once it runs, bump the tag in all three places: `rb5009-containers.rsc`, `router_container_images`
   in group_vars, and the **Images** line above, and commit.

**Rollback**: the same stop, set and start with the old tag. For AdGuard, put the saved
config back after the stop:
`scp AdGuardHome.yaml.pre-bump router:usb1/adguard/conf/AdGuardHome.yaml`.

## Open items

- Update channel is **stable** (checked 2026-11-12; WinBox/WebFig: System → Packages →
  Check For Updates). Now that the router runs containers, its kernel is their
  isolation boundary, so install stable updates promptly, then
  `/system routerboard upgrade` + a second reboot for the matching firmware.
- The bridge's `vlan-filtering=yes` is no longer unused once the guest VLAN rsc is
  applied — see "Guest WiFi" above. (Its one bridge-vlan row before that was just the
  dynamic, pvid-driven VLAN 1 entry covering untagged traffic; there were no other
  static rows despite what an earlier version of this note said.)
