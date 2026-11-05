# Metrics (FreeBSD jail)

Energy dashboards for the smart meter, and the intended base for rebuilding the
monitoring that was retired from k8s. Bastille jail at `172.16.3.25` on **midgard**.
Grafana is at **https://grafana.xs4some.nl**, reachable from the LAN only.

```
p1meter jail ──MQTT p1meter/state──▶ Telegraf ──Influx line protocol──▶ VictoriaMetrics ◀── Grafana
   (USB P1)        (mqtt jail)          └──────────── metrics jail ────────────┘            ▲
                                                                     ingress (Caddy, LAN-only)
```

| Component | Port | Config | Data |
|---|---|---|---|
| VictoriaMetrics | 8428 | `/etc/rc.conf.d/victoria_metrics` (rendered, 0600) | `/var/db/victoria-metrics` |
| Telegraf | — | `/usr/local/etc/telegraf.conf` (rendered) | — |
| Grafana | 3000 | `/usr/local/etc/grafana/grafana.ini` (rendered, 0640) | `/var/db/grafana` |

- **Series** are named `p1meter_<field>` after the JSON keys the p1meter daemon
  publishes (`p1meter_power_delivered`, `p1meter_gas_delivered`, …). Telegraf uses the
  meter's own timestamp, not the time the message arrived.
- **Retention** is `metrics_vm_retention` (5 years). At 10-second resolution that's a
  few GB at most.
- **Dashboards are code.** `files/dashboards/*.json` is provisioned read-only into the
  *Home* folder. To change one, edit it in Grafana, export the JSON (*Share → Export*),
  commit it here and redeploy. Saving in the UI is disabled.
- **Datasource:** the stock Prometheus type pointed at VictoriaMetrics (`uid:
  victoriametrics`). MetricsQL is a superset of PromQL, so no plugin is needed.

### Energy dashboard

Net power now, and used / returned / net / gas so far today. Below that: live power
(returned drawn below zero), net power, voltage and current per phase, gas per hour,
and the last 30 days of electricity and gas per day.

Day buckets are aligned to **UTC** midnight (01:00 local in winter, 02:00 in summer),
because that's how VictoriaMetrics aligns `1d` steps. The "today" stats use Grafana's
`now/d`, so they do start at local midnight.

## Login (Pocket-ID)

SSO goes through Pocket-ID at `auth.xs4some.nl`. Everyone who can log in to Pocket-ID
gets **Viewer**, and members of the Pocket-ID group **`grafana_admins`** get
**Admin**. SSO stays **off** until the client credentials are in the vault. One-time
setup:

1. In Pocket-ID's admin UI, under *OIDC Clients*, add a client named **Grafana** with
   callback URL `https://grafana.xs4some.nl/login/generic_oauth`, and tick PKCE.
2. Optionally create the group `grafana_admins` and add yourself to it.
3. Put `GRAFANA_OIDC_CLIENT_ID` and `GRAFANA_OIDC_CLIENT_SECRET` in `.env.secrets`,
   vault them as `metrics_grafana_oidc_client_id` / `metrics_grafana_oidc_client_secret`
   (`ansible-vault encrypt_string`), and re-run `--tags metrics`.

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
ansible-playbook site.yaml --tags bootstrap        # syncs Bastillefile + files/
ansible-playbook site.yaml --tags metrics
ansible-playbook site.yaml --tags ingress,backup   # grafana.xs4some.nl route + backup mounts
```
