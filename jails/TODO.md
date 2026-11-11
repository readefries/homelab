TODO:
- make quad9 default resolver for jails and host
- make sure jails use latest from ports
- OBSOLETE (2026-09, asgard decommissioned/hardware sold): "make sure mnemonic/asgard
  can hand over to each other", "authdns should be served by both asgard and mnemonic",
  "assure asgard mirrors the IPs for workload in 172.16.2.0/24 and doesn't copy
  mnemonic's" — all three were about the two-host setup that no longer exists. mnemonic
  is now the only host, permanently; see jails/host-config/ansible/inventory.
- RETIRED (2026-11-11): tailscale. Remote access is WireGuard on the router now
  (router/rb5009-wireguard.rsc); tailscaled, its role and IPv4 forwarding on mnemonic
  are gone.
- immich exposure: settled as LAN-only for now, NOT public (see jails/immich/README.md).
  Note podman on FreeBSD is rootful-only either way — the thing that was rejected is
  `--privileged`, which is only needed for GPU transcoding. If immich ends up genuinely
  unreachable from the WAN, that trade is worth revisiting.
- add svg logo of 🐒 (maybe use: https://www.toolsrail.com/emoji-tools/svg-emoji-generator.php) to use for bimi logo on xs4some.nl
