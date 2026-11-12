TODO:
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
