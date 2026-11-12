TODO:
- mnemonic's NIC (rge0, Realtek 2.5G) stops passing traffic after EVERY router reboot:
  link up on both ends, but no ARP answers until the interface is bounced. Seen
  2026-11-12 three times (device-mode reboot, the 7.25.1 upgrade, the firmware reboot),
  with both the old and the new if_rge.ko.
    1. DONE 2026-11-12: devd LINK_UP rule + net-recover-linkup.sh bounces within ~30s
       of the router being back (tested on an epair and with a real rge0 bounce; not
       yet through a real router reboot — check /var/log/net-recover.log after the
       next one).
    2. Still open, but mostly moot now: net-recover.sh (cron) merges two outages when
       the second starts before its next once-a-minute run, so it skipped its bounce
       and rebooted (19:21 on 2026-11-12). The link-up script bounces per link event,
       so this only matters if that fails.
- after a few quiet days (cut over 2026-11-12): DNS + MQTT cleanup on mnemonic and in
  the repo. AdGuard and Mosquitto now run as containers on the RB5009; the `dns` and
  `mqtt` jails are stopped with `boot off`, kept only for rollback. Checklist:
  router/README.md, "After a few quiet days: repo cleanup".
- the ESP32 doorbell is dead (hardware; no DHCP lease, no MQTT data in 30 days, won't
  come back up — 2026-11-12). doorbell.yaml(.j2) stays for a repair or replacement;
  its broker is 172.16.3.15, which is still right. Drop the config if it's retired.
- planned reboot of mnemonic (needs someone at home): the 2026-11-12 host upgrade
  installed realtek-rge-kmod built for 15.1 (the old one was a 15.0 build); the new
  if_rge.ko only loads on the next boot. Fallbacks if the NIC doesn't come up: boot
  environment `pre-pkg-20261112` (bectl / loader menu) or the old module at
  /boot/modules/if_rge.ko.pre-20261112.
- zigbee2mqtt is stuck on node20: node20 went EOL 2026-04 and left the pkg repo, and so
  did the comms/zigbee2mqtt package (installed: 2.0.0). simdjson stays `pkg lock`ed
  (5.0.5) in that jail only, because the last node20 build links libsimdjson.so.34 and
  the repo's simdjson 5.1.1 ships .so.36. Way out: z2m from source on node24 in the jail
  (pnpm + a native serialport build, needs python/gmake), or as a container on the
  RB5009 (needs the ConBee on the router via a USB hub, and USB serial passthrough).
  syncthing was moved to node24 on 2026-11-12 and its simdjson lock removed.
- immich exposure: settled as LAN-only for now, NOT public (see jails/immich/README.md).
  Note podman on FreeBSD is rootful-only either way — the thing that was rejected is
  `--privileged`, which is only needed for GPU transcoding. If immich ends up genuinely
  unreachable from the WAN, that trade is worth revisiting.

DONE:
- quad9 as default resolver for jails and host — `upstream_resolvers` in group_vars,
  rendered into resolv.conf by bastille-install.
- jails on latest ports — `pkg_branch: latest` + nightly snapshotted
  jail-pkg-upgrade.sh. p1meter and metrics were still on quarterly (created after the
  last bastille-install run); fixed 2026-11-12 by re-running `--tags bootstrap`.
  Re-run that after creating a new jail if its template didn't inherit the override.
- 🐒 BIMI logo for xs4some.nl — lives in codeberg.org/readefries/web
  (static/.well-known/bimi/logo.svg), served by Codeberg Pages.
- RETIRED (2026-11-11): tailscale. Remote access is WireGuard on the router now
  (router/rb5009-wireguard.rsc); tailscaled, its role and IPv4 forwarding on mnemonic
  are gone.
- OBSOLETE (2026-09, asgard decommissioned/hardware sold): the three two-host items
  (mnemonic/asgard handover, authdns on both hosts, asgard mirroring 172.16.2.0/24).
  mnemonic is the only host now; see jails/host-config/ansible/inventory.
