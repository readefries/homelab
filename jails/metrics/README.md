# Metrics (FreeBSD jail)

Dashboards and alerting for the homelab: the smart meter, the Zigbee devices, outside
weather, the mnemonic host itself and the RB5009 router. Bastille jail at `172.16.3.25`
on **mnemonic**. Grafana is at **https://grafana.xs4some.nl**, reachable from the LAN
only.

```
                     ┌──────────────────── metrics jail ────────────────────┐
p1meter/state ─┐     │                                                      │
zigbee2mqtt/+ ─┴MQTT─▶ Telegraf ─┐                                          │
Open-Meteo ─────HTTP─▶    "      ├─Influx line protocol─▶ VictoriaMetrics ◀── Grafana ──▶ ntfy.sh
RB5009 ───SNMPv3─────▶    "      │                              ▲          │     ▲
                     └───────────┼──────────────────────────────┼──────────┘     │
mnemonic host: Telegraf ──────────┘ (cpu, mem, zfs, smart, net, temps, checks)    ingress (Caddy, LAN-only)
```

| Component | Port | Config | Data |
|---|---|---|---|
| VictoriaMetrics | 8428 | `/etc/rc.conf.d/victoria_metrics` (rendered, 0600) | `/var/db/victoria-metrics` |
| Telegraf (jail) | — | `/usr/local/etc/telegraf.conf` (rendered, 0640) | — |
| Grafana | 3000 | `/usr/local/etc/grafana/grafana.ini` (rendered, 0640) | `/var/db/grafana` |
| Telegraf (host) | — | mnemonic's `/usr/local/etc/telegraf.conf` (`host-metrics` role) | — |

- **Retention** is `metrics_vm_retention` (5 years).
- **Dashboards are code.** `files/dashboards/*.json` is provisioned read-only into the
  *Home* folder. To change one, edit it in Grafana, export the JSON (*Share → Export*),
  commit it here and redeploy. Saving in the UI is disabled.
- **Datasource:** the stock Prometheus type pointed at VictoriaMetrics (`uid:
  victoriametrics`). MetricsQL is a superset of PromQL, so no plugin is needed.

## What gets collected

| Source | Collected by | Series | Notes |
|---|---|---|---|
| P1 meter (`p1meter/state`) | jail Telegraf, MQTT | `p1meter_<field>` | Uses the meter's own timestamp |
| zigbee2mqtt (`zigbee2mqtt/<device>`) | jail Telegraf, MQTT | `zigbee_<field>{device="…"}` | Only `temperature`, `device_temperature`, `power`, `energy`, `battery` and `state*` (ON/OFF → 1/0). Devices report on change, so panels use `last_over_time(…[1h])` |
| Open-Meteo | jail Telegraf, HTTP every 15 min | `weather_<field>` | `metrics_weather_latitude/longitude`, the automations jail's location. No API key |
| RB5009 | jail Telegraf, SNMPv3 every 30 s | `router`, `router_interface_*{name=…}`, `router_cpu_load`, `router_gauge_value{sensor=…}` | Numeric OIDs, no MIB files. See below |
| mnemonic | host Telegraf (`host-metrics` role) | `cpu_*`, `mem_*`, `system_*`, `net_*`, `diskio_*`, `zfs_pool_*`, `zfs_dataset_*`, `smart_*`, `amdtemp_celsius`, `cpu_temp_celsius`, `alert_check_ok{check=…}` | Runs as root (zfs, smartctl, sysctl). `amdtemp` is loaded for CPU temperatures |

`alert_check_ok` is the alerting role's shell checks, as data. The host's
`alert-states.sh` turns each `/var/db/alerting/<check>.state` into 1 (ok) or 0
(failing), skipping checks no longer in `/etc/crontab`.

## Dashboards

- **Energy:** net power now, and used / returned / net / gas so far today, with the cost
  of electricity, gas and both today and what the current power costs per hour. Below
  that: live power, per-phase power, voltage and current, gas per hour, 30 days of
  electricity and gas per day, 30 days of cost per day, and 60 days of gas per day
  against outside temperature. The prices are hidden constants in `energy.json`
  (`price_normal` for tariff 2, `price_low` for tariff 1, `price_gas`; EUR incl. VAT and
  energy tax): change them there when the contract changes. Costs leave out fixed
  charges, grid fees and the energy-tax refund, and net returned energy per tariff
  (saldering, which ends 2027-01-01).
- **Home:** outside, hallway and switch temperatures, on/off timelines for every switch
  (the hallway's inside and outside lights separately), the hallway switch's power and
  energy per day, the motion sensor's battery, and outside humidity and wind.
- **Homelab** (a `host` dropdown: mnemonic or edge): status of the shell checks, CPU, load, memory, temperatures, network,
  disk I/O, pool usage, space per jail, SMART health and NVMe wear.
- **Router:** internet up/down, WAN traffic, traffic per port and for guest Wi-Fi, CPU,
  temperature, memory, DHCP leases, uptime, and interface errors (only when there are
  any).

Day buckets are aligned to **UTC** midnight (01:00 local in winter, 02:00 in summer),
because that's how VictoriaMetrics aligns `1d` steps. The "today" stats use Grafana's
`now/d`, so they do start at local midnight.

## Alerts (Grafana → ntfy)

Provisioned from `roles/metrics/templates/grafana-alerting.yaml.j2`, sent to the same
ntfy topic as the shell checks (`ntfy_topic`), via ntfy.sh's built-in `grafana`
template. They cover what the **alerting role's shell checks** can't see, and don't
replace them. The shell checks (jails down, backups stale, ZFS health, z2m bridge,
podman) keep working when this jail is down, which no Grafana alert can.

| Alert | Fires when |
|---|---|
| P1 meter silent | no `p1meter_*` data for 15 min |
| Host metrics silent | no host Telegraf data for 15 min |
| ZFS pool filling up | a pool over 80% for 30 min |
| Disk SMART health failing | any device reports unhealthy |
| NVMe running hot | over 70 °C for 10 min |
| CPU running hot | over 85 °C for 10 min |
| Host swapping | swap over 50% for 30 min |
| Zigbee battery low | a device under 15% for an hour |
| Router not answering SNMP | no router data for 15 min |
| Router running hot | the RB5009's CPU over 75 °C for 10 min |

There's deliberately no "internet down" alert: it would have to go out through ntfy.sh,
which is unreachable while the internet is down. The Router dashboard shows it instead.

## Router (SNMPv3)

The RB5009 answers read-only SNMPv3 (`authPriv`, SHA1 + AES) for user `metrics`, from
`172.16.3.25` only. See [`router/rb5009-snmp.rsc`](../../router/rb5009-snmp.rsc), which
also locks the factory `public` community down. The passphrases are
`metrics_router_snmp_auth_password` / `metrics_router_snmp_priv_password` in the vault.
Gauge values are integers: temperatures in °C, voltages in 0.1 V, power in 0.1 W.

## Gotcha: Telegraf needs `allow.mlock` in a jail

Telegraf keeps password-type settings (the SNMP passphrases) in `mlock`ed memory, and a
jail isn't allowed `mlock` by default. Telegraf then **hangs forever at config load**,
with no error and before any plugin runs. That includes the rc script's own `telegraf
config check`, so `service telegraf start` hangs too. Telegraf's `--unprotected` flag
doesn't help, because the check doesn't pass `telegraf_flags`. The metrics role adds
`allow.mlock;` to the jail's `jail.conf` and applies it live with `jail -m`.

## Login (Pocket-ID)

SSO goes through Pocket-ID at `auth.xs4some.nl`. Everyone who can log in to Pocket-ID
gets **Viewer**, and members of the Pocket-ID group **`grafana_admins`** get
**Admin**. The client is Pocket-ID's **Grafana** OIDC client (callback
`https://grafana.xs4some.nl/login/generic_oauth`, PKCE). Its credentials are
`metrics_grafana_oidc_client_id` / `metrics_grafana_oidc_client_secret` in the vault,
and SSO stays off if they're missing.

The local **`admin`** account is the break-glass login (`metrics_grafana_admin_password`
in the vault, `GRAFANA_ADMIN_PASSWORD` in `.env.secrets`). Grafana only applies that
password when it **creates** its database. To rotate it later:

```sh
jexec metrics su -m grafana -c 'grafana cli --homepath /usr/local/share/grafana \
  --config /usr/local/etc/grafana/grafana.ini admin reset-admin-password <new>'
```

## MQTT auth

Telegraf connects anonymously, because the broker still has `allow_anonymous true` and
no `password_file`. Once a `metrics` user exists in the broker's pwfile, vault its
password as `metrics_mqtt_password` and redeploy; the template then adds the
credentials.

## Backups

Two jobs in `backup_jobs` (group_vars), both run by the backup jail at 03:00:

- **`metrics_grafana`**: `/var/db/grafana` (users and preferences). `grafana.db` gets
  the backup script's usual SQLite checkpoint and integrity check.
- **`metrics_vm`**: `/var/db/victoria-metrics/snapshots`, **not** the live data
  directory, since a copy of a running VictoriaMetrics isn't consistent. The jail's
  `/etc/cron.d/vm-snapshot` replaces the snapshot at 02:40, so the backup always picks
  up exactly one fresh snapshot.

The `snapshots` directory must be owned by `victoria-metrics`. The backup jail
nullfs-mounts it, and if the backup role creates it first it's owned by root, so
VictoriaMetrics can't write snapshots there. The metrics role fixes the ownership and
takes a snapshot if none exists.

To restore VictoriaMetrics: `service victoria-metrics stop`, replace the contents of
`/var/db/victoria-metrics/data` with the snapshot's, `chown -R victoria-metrics`, then
start it again.

## The auth key

`metrics_vm_auth_key` guards VictoriaMetrics' **delete** and **snapshot** APIs. Writes
and queries are open to the LAN, the same trust model as the mqtt broker. In a
shared-IP jail, `127.0.0.1` maps to the jail's own address, so "localhost only" isn't
available here. For example:

```sh
fetch -qo - "http://172.16.3.25:8428/api/v1/query?query=p1meter_power_delivered"
```

## Deploy

```sh
cd jails/host-config/ansible
ansible-playbook site.yaml --tags bootstrap        # syncs Bastillefile + files/ (dashboards)
ansible-playbook site.yaml --tags metrics
ansible-playbook site.yaml --tags host-metrics     # Telegraf on mnemonic itself
ansible-playbook site.yaml --tags ingress,backup   # grafana.xs4some.nl route + backup mounts
```

The VictoriaMetrics service is `victoria-metrics` (`service victoria-metrics restart`),
while its rc variables use `victoria_metrics`.
