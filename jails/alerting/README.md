# Alerting (host-level, no jail)

> Historical mnemonic checks. The active Linux stack uses its user systemd units,
> fail2ban and metrics alerting; remaining FreeBSD checks apply only to retained
> `edge` workloads.

Lightweight, event/state-change-driven alerting for retained FreeBSD hosts —
deliberately **not** a metrics/dashboard stack. The old k3s Prometheus + Alertmanager
setup was added but never actually used, so this replaces it with just enough to know
when something genuinely needs attention: a handful of cron-driven shell checks plus
one syslog-piped event alert, all delivered through [ntfy.sh](https://ntfy.sh) so
there's no self-hosted receiver to run or maintain.

Applied host-wide via the `alerting` Ansible role (`freebsd_hosts` — every host runs
the same checks, scoped to whatever's actually deployed there), not per jail-group.

## Delivery: ntfy.sh

A public, free, topic-based pub/sub service — `curl -d "message" ntfy.sh/<topic>`
sends, and the [ntfy app](https://ntfy.sh/app) (or a plain browser/`curl` poll)
subscribes. No inbound firewall rules, no self-hosted Gotify/Alertmanager, nothing to
patch. The topic name is effectively a shared secret (anyone who knows it can read or
send on it), so it's a random, hard-to-guess string kept in the vault
(`ntfy_topic`) and rendered to a root-only file (`/usr/local/etc/ntfy-topic`) rather
than baked into any script.

`files/ntfy-alert.sh <priority> <title> <message>` is the one place that talks to
ntfy; every check script calls it (indirectly, via `alert-lib.sh`) instead of
`curl`-ing ntfy directly.

## Alert-on-change, not alert-on-every-run

`files/alert-lib.sh` provides `alert_if_changed <name> <ok|bad> [priority] [title]
[message]`, tracking each check's last state in `/var/db/alerting/<name>.state`. A
check only actually notifies when the state **flips** (ok→bad sends the alert;
bad→ok sends a "Recovered" notice) — not on every cron tick it happens to still see
the same already-known problem. This is the difference between one page and getting
paged every 30 minutes for the same outage.

## Checks

| Script | Runs | Deployed on | Alerts on |
|---|---|---|---|
| `check-zfs.sh` | every 30 min | all `freebsd_hosts` | any zpool not `ONLINE`, or ≥85% full |
| `check-jails.sh` | every 30 min | all `freebsd_hosts` | a jail expected on this host (per inventory group membership) isn't in `bastille list` |
| `check-backups.sh` | daily at 08:00 | `backup_hosts` only | a `backup_jobs` heartbeat (`jail-backup.sh` touches `.../var/db/backup-heartbeat/<name>.ok` on success) is missing or >6h old |
| `check-zigbee2mqtt.sh` | every 30 min | hosts with both `mqtt` + `zigbee2mqtt` jails | `zigbee2mqtt/bridge/state` isn't `online` |
| `carp-alert.sh` | event-driven (syslog pipe) | all `freebsd_hosts` | a genuine unexpected CARP failover |

`check-jails.sh`'s expected-jail list is computed per host in the role's
`tasks/main.yaml` from inventory group membership (any `<name>_hosts` group the host
belongs to implies a jail named `<name>` should be running) — no separate list to keep
in sync by hand.

## CARP failover alert (event-driven, not polled)

FreeBSD logs CARP transitions via kernel syslog, e.g.:

```
carp: 10@rge0: BACKUP -> MASTER (master timed out)
```

Keyed specifically on the `"master timed out"` substring — it only appears on a real
unexpected failover, not on routine boot-time CARP init (`"hardware interface up"`,
`"initialization complete"`), keeping this low-noise. Base `syslogd` can't filter by
message content, so every `kern.notice` line is piped to `carp-alert.sh`, which does
the substring grep itself:

```
kern.notice   |/usr/local/sbin/carp-alert.sh
```

**Gotcha found live**: this line must be inserted *before* the `include
/etc/syslog.d` lines in `/etc/syslog.conf`, not appended at EOF. FreeBSD's shipped
`/etc/syslog.d/ppp.conf` sets a `!ppp` program filter that's never reset afterwards,
so it leaks past the `include` boundary and silently restricts anything appended
after it to messages tagged `ppp` (i.e. never matches). The role anchors the insert
right after the base file's own `!*` (all-programs) reset line instead.

Also note: `logger -p kern.notice ...` from a normal user/root shell does **not**
exercise this path for testing — BSD syslogd remaps user-injected `kern` facility
messages to `user` facility (anti-spoofing), so only real kernel-originated messages
hit the `kern.notice` selector. Test the parsing logic directly instead: `echo
'carp: 10@rge0: BACKUP -> MASTER (master timed out)' | /usr/local/sbin/carp-alert.sh`.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit freebsd_hosts --tags alerting
```

## Status

**Historical mnemonic deployment** (2026-07-26). The old checks ran clean; verified
end-to-end by forcing each into a `bad` state and back (missing jail, stale backup
heartbeat, zigbee2mqtt bridge down, and a manually piped CARP failover line) —
alerts and "Recovered" notices both arrived on the ntfy topic as expected, with no
duplicate alerts on repeated `bad` runs.

**Single host permanently** — asgard was decommissioned 2026-09 (hardware sold)
before this was ever extended there; mnemonic is the only host now, not a
still-pending rollout target.
