TODO:
- mnemonic's NIC (rge0, Realtek 2.5G) stops passing traffic after EVERY router reboot:
  link up on both ends, but no ARP answers until the interface is bounced. Seen
  2026-11-12 three times (device-mode reboot, the 7.25.1 upgrade, the firmware reboot),
  with both the old and the new if_rge.ko. net-recover fixes it, but only after 180s
  (bounce) or 600s (reboot). Two fixes worth doing:
    1. a devd rule on rge0 LINK_UP that bounces the interface (or runs net-recover)
       once the gateway doesn't answer within ~10s: recovery in seconds, not minutes.
    2. net-recover merges two outages when the second starts before its next
       once-a-minute run: it had already bounced, so it skipped straight to the
       600s reboot (19:21 on 2026-11-12). Clear the outage state as soon as the
       gateway answers, or bounce again when the link went down/up in between.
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
- simdjson is `pkg lock`ed (5.0.5) in syncthing and zigbee2mqtt, so the nightly upgrade
  skips it there. Reason: the latest-branch simdjson 5.1.1 ships libsimdjson.so.36 while
  the installed node20-20.20.2_3 links libsimdjson.so.34 — unlocking would break node
  (zigbee2mqtt itself, filen-cli in syncthing). Unlock (`pkg unlock simdjson` in both
  jails, then upgrade) once the repo's node20 is rebuilt against .so.36:
  `pkg rquery '%n-%v' node20` showing a newer revision than 20.20.2_3 is the signal.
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
