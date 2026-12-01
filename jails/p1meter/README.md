# P1 meter

> **Moved 2026-12-01:** this now runs as a container on the RB5009 (image
> `codeberg.org/readefries/p1meter`, built from `files/p1meter.py` by
> [`router/p1meter/build.sh`](../../router/p1meter/build.sh); router side in
> [`router/rb5009-p1meter.rsc`](../../router/rb5009-p1meter.rsc)). The cable is on the
> router's USB hub, published by `/port remote-access` (raw stream on TCP 7001, LAN only);
> the container reads `socket://172.16.3.254:7001`. The jail below is stopped with
> `boot off` and kept for rollback: re-add its play in `site.yaml`, set
> `p1meter_serial_url: ""` and move the cable back to mnemonic. Update the image with
> `build.sh push`, then `/container stop p1meter`, `/container repull p1meter` (or
> remove+add), `/container start p1meter`.

## The original jail

Reads the smart meter's P1 port and publishes it to Mosquitto. Bastille jail at
`172.16.3.24` on **mnemonic**, stateless (the meter is the source of truth, so no
backup).

- **Meter:** DSMR 5.0 (`/CTA5ZIV-METER`), three-phase, with returned energy (solar) and
  a gas meter on M-Bus channel 1. Sends a telegram every second at 115200 8N1.
- **Cable:** USB FTDI FT232R (`0403:6001`, serial `AB40NBU1`) with a built-in
  inverter, so no signal inversion is needed in software. Shows up as `uftdi` →
  `/dev/cuaUN`.
- **Daemon:** `/usr/local/bin/p1meter` (`files/p1meter.py`), Python with pyserial and
  paho-mqtt. Checks every telegram's CRC16 and drops bad ones. Logs to syslog under
  the `p1meter` tag.

## MQTT

| Topic | Retained | Content |
|---|---|---|
| `p1meter/state` | yes | JSON: energy totals per tariff (kWh), power used/returned in total and per phase (kW), voltage and current per phase, `tariff`, power-failure counters, `gas_delivered` (m³), and the meter's own `timestamp` / `gas_timestamp` |
| `p1meter/availability` | yes | `online` / `offline` (last will) |
| `homeassistant/sensor/p1meter/<key>/config` | yes | Home Assistant MQTT discovery, one per field |

The state is published every `p1meter_live_interval` seconds (10, in group_vars), and
straight away when the tariff changes or a new gas reading arrives (the gas meter
reports every 5 minutes).

```sh
mosquitto_sub -h 172.16.3.15 -t 'p1meter/#' -v
```

## Finding the port

The cable is located **by its FTDI serial number** in `sysctl dev.uftdi`, re-checked
every time the port is opened, and never by a `/dev/cuaUN` number. Unit numbers on
mnemonic drift: the ConBee II next to it has gone from `cuaU0` to `U1` to `U2`, and the
two devices share the `cuaU` namespace. That makes plain `daemon -r` restarts safe here,
unlike in zigbee2mqtt (see its `z2m.rc.conf`).

The devfs ruleset (`p1meter_devfs_ruleset`, 21) exposes every `cuaU*`, so the jail can
also see the ConBee, and the zigbee2mqtt jail can see the P1 cable. Each daemon picks
its own device by USB identity. The port is opened with `exclusive=True`.

If the cable is replaced, update `p1meter_cable_serial` in group_vars. If no matching
cable is found, the daemon logs an error and retries every 10 s.

## Deploy

```sh
cd jails/host-config/ansible
ansible-playbook site.yaml --tags bootstrap   # syncs the Bastillefile + files/
ansible-playbook site.yaml --tags p1meter
```

## Runbook

```sh
# Is it reading?
jexec p1meter service p1meter status
jexec p1meter tail /var/log/messages             # daemon -T logs to the jail's syslog

# Which tty is the cable on right now?
sysctl dev.uftdi | grep -E 'sernum|ttyname'

# Raw telegram, bypassing the daemon (stop it first; the port is opened exclusively)
jexec p1meter service p1meter stop
(stty 115200 cs8 -parenb -cstopb raw -echo; timeout 3 cat) < /dev/cuaU1
jexec p1meter service p1meter start
```
