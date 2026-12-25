# Metrics

Telegraf collects, VictoriaMetrics stores and Grafana shows and alerts, each a container
in the Linux stack ([`linux/README.md`](../README.md)). Grafana is LAN-only, at
`grafana.xs4some.nl`.

- **Config** is in [`config/metrics/`](../config/metrics/).
- **Dashboards are code.** [`grafana/dashboards/*.json`](../grafana/dashboards/) is
  provisioned read-only. To change one, edit it in Grafana, export the JSON (*Share →
  Export*), commit it here and redeploy. Saving in the UI is disabled.
- **Datasource:** the stock Prometheus type pointed at VictoriaMetrics (`uid:
  victoriametrics`). MetricsQL is a superset of PromQL, so no plugin is needed.

## What gets collected

| Source | Collected over | Series | Notes |
|---|---|---|---|
| P1 meter (`p1meter/state`) | MQTT | `p1meter_<field>` | Uses the meter's own timestamp |
| Solar (`envoy/state`, `envoy/inverter/+`) | MQTT | `envoy_*`, `envoy_inverter_*{serial=…}` | See [`router/README.md`](../../router/README.md) |
| zigbee2mqtt (`zigbee2mqtt/<device>`) | MQTT | `zigbee_<field>{device="…"}` | Only `temperature`, `device_temperature`, `power`, `energy`, `battery` and `state*` (ON/OFF → 1/0). Devices report on change, so panels use `last_over_time(…[1h])` |
| Open-Meteo | HTTP, every 15 min | `weather_<field>` | No API key |
| RB5009 | SNMPv3, every 30 s | `router`, `router_interface_*{name=…}`, `router_cpu_load`, `router_gauge_value{sensor=…}` | Numeric OIDs, no MIB files. See below |
| The edge host | Telegraf itself | `cpu_*`, `mem_*`, `system_*`, `swap_*`, `net_*`, `disk_*`, `diskio_*` | `host="edge"` |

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
- **Homelab:** the edge host: uptime, CPU, load, memory, network, disk I/O and the root
  filesystem.
- **Solar:** production, grid and estimated house consumption, output per panel and energy
  per day.
- **Router:** internet up/down, WAN traffic, traffic per port and for guest Wi-Fi, CPU,
  temperature, memory, DHCP leases, uptime, and interface errors (only when there are
  any).

Day buckets are aligned to **UTC** midnight (01:00 local in winter, 02:00 in summer),
because that's how VictoriaMetrics aligns `1d` steps. The "today" stats use Grafana's
`now/d`, so they do start at local midnight.

## Alerts (Grafana → ntfy)

Provisioned from [`grafana/grafana-alerting.yaml.j2`](../grafana/grafana-alerting.yaml.j2),
which `scripts/configure-grafana-alerting.sh` fills in on the host, and sent to
`ntfy_topic` via ntfy.sh's built-in `grafana` template.

| Alert | Fires on |
|---|---|
| P1 meter silent | no `p1meter_*` data |
| Host metrics silent | no Telegraf data from the edge host |
| Root filesystem filling up | disk usage of `/` |
| Host swapping | swap usage |
| Zigbee battery low | the lowest battery level per device |
| Router not answering SNMP | no router data |
| Router running hot | the RB5009's CPU temperature |

The thresholds are in the template. There's deliberately no "internet down" alert: it would
have to go out through ntfy.sh, which is unreachable while the internet is down. The Router
dashboard shows it instead.

## Router (SNMPv3)

The RB5009 answers read-only SNMPv3 (`authPriv`, SHA1 + AES) for user `metrics`. See
[`router/rb5009-snmp.rsc`](../../router/rb5009-snmp.rsc), which also limits who may ask and
locks the factory `public` community down. The passphrases are
`metrics_router_snmp_auth_password` / `metrics_router_snmp_priv_password` in the vault.
Gauge values are integers: temperatures in °C, voltages in 0.1 V, power in 0.1 W.

## Login (Pocket-ID)

SSO goes through Pocket-ID at `auth.xs4some.nl`. Everyone who can log in to Pocket-ID
gets **Viewer**, and members of the Pocket-ID group **`grafana_admins`** get
**Admin**. The client is Pocket-ID's **Grafana** OIDC client (callback
`https://grafana.xs4some.nl/login/generic_oauth`, PKCE). Its credentials are
`metrics_grafana_oidc_client_id` / `metrics_grafana_oidc_client_secret` in the vault,
and SSO stays off if they're missing.

The local **`admin`** account is the break-glass login (`metrics_grafana_admin_password`
in the vault, `GRAFANA_ADMIN_PASSWORD` in `.env.secrets`). Grafana only applies that
password when it **creates** its database; after that, change it with
`grafana cli admin reset-admin-password` in the container.

## Backups and the auth key

The nightly `scripts/backup-upload.sh` backs up Grafana's data and a fresh VictoriaMetrics
**snapshot**: a copy of a running VictoriaMetrics isn't consistent. `metrics_vm_auth_key`
guards its delete and snapshot APIs.
