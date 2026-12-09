# net-recover (host-level, no jail)

> Retired with mnemonic on 2026-12-09. This document is retained as history.

Lets mnemonic recover by itself when it loses the LAN, instead of needing a manual
power cycle (which happened once after a router reboot, see `host_vars/mnemonic.yaml`).
Like [`alerting`](../alerting), a host-level role with no jail of its own.

`/usr/local/sbin/net-recover.sh` runs every minute from cron and pings the LAN gateway
(`default_gateway`, the RB5009):

| Gateway unreachable for | Action |
|---|---|
| 3 min | bounce `rge0` and `rge1` (down/up), once per outage |
| 10 min | reboot, at most once per hour |
| back again | one ntfy alert with the duration and what was done |

The first 5 minutes after boot are skipped. Thresholds are in
[`roles/net-recover/defaults/main.yaml`](../host-config/ansible/roles/net-recover/defaults/main.yaml).
Logs: `/var/log/net-recover.log` and syslog (tag `net-recover`). State:
`/var/db/net-recover/`.

**Planned router work longer than an hour**: `touch /var/db/net-recover/disable`
first, and remove it afterwards. Otherwise mnemonic reboots once an hour for nothing.

## No hardware watchdog

This was meant to sit on top of a hardware watchdog (`watchdogd`), which would also
cover a hung kernel. Tested 2026-11-11: there isn't one on the GMKtec M5 Plus.

- `amdsbwd` finds the AMD FCH watchdog but reports `watchdog hardware is disabled`
  (BIOS `M5 PLUS 1.03`), and the attach fails.
- The ACPI tables have no `WDAT`, so `wdatwd` has nothing to use either.

A kernel panic still reboots on its own (FreeBSD default). A hard hang does not. If a
BIOS update or setup option ever enables the FCH watchdog, add `watchdogd_enable="YES"`
with `amdsbwd_load="YES"` in `/boot/loader.conf`.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --tags net-recover
```
