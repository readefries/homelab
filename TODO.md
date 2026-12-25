# TODO

## Mail

- Complete Phase B:
  1. verify the live DANE/TLSA record against the Caddy certificate;
  2. publish the MTA-STS policy with both `mx.soverin.net` and
     `mail.xs4some.nl`, then wait out `max_age`;
  3. switch MX to `mail.xs4some.nl`;
  4. observe delivery for a quiet period while keeping getmail;
  5. set SMTP TLS to `encrypt` and Rspamd rejection to its real score;
  6. remove getmail after the final Soverin-rule and queue checks.
- For family mailboxes, complete the remaining imapsync runs, remove the obsolete
  Soverin accounts, add their addresses as aliases on the catch-all, and configure
  the remaining clients/phones.
- Disable Soverin filing rules only after confirming all required mail reaches the
  Linux mailbox through its original recipient or normal headers.
- Configure Thunderbird and the Sieve add-on where still pending.

## CalDAV and Soverin

- Configure Elizabeth's phone against Radicale. Afterwards, remove the remaining
  Soverin relay pairs and retire the no-longer-needed Soverin accounts.
- Identify which client still writes calendar/contact changes to Soverin. Keep the
  bidirectional synchronization pairs until that is known.
- Preserve feed synchronization and the existing Radicale mirror shares.
- The two `.ics` feeds, three Soverin relay pairs and HomeCtrl feed now run in the
  Linux `vdirsyncer` container; keep its status under `data/vdirsyncer/status/` and
  remove pairs only after their source account has moved.

## Documentation and cleanup

- Keep mail MTA-STS, TLSA and MX documentation synchronized across this repository
  and `codeberg.org/readefries/web`.
- Restore a daily check for new router container images: the old one ran on the FreeBSD
  edge host. The pinned versions are in `router_container_images` (Ansible group_vars).
- Rewrite the passages in `router/` that still describe the jails and mnemonic.
- Periodically remove old restore snapshots only after production, backup and
  restore checks have passed for a quiet period.
- Doorbell hardware remains retired until repaired or replaced; its ESPHome config
  is retained for that purpose.
- Remove the temporary UniFi `10.20.0.22:8080` DNAT after all adopted devices have
  permanently learned `172.16.31.1:8080`.

## Completed

- `mnemonic` was wiped and shipped to its new owner on 2026-12-09. There is no
  remaining host, jail rollback copy, package-upgrade path or network recovery
  work on that machine.
- AdGuard, Mosquitto, zigbee2mqtt, p1meter and automations moved to RouterOS
  containers.
- The active mail, web, identity, calendar, metrics and sync workloads moved to the
  Debian/rootless Podman recovery stack.
- UniFi moved to Linux on 2026-12-10. The backup restored 2 U7NHD access points,
  1 Flex Mini switch and 3 WLANs; all three devices report fresh timestamps to the
  Linux controller.
