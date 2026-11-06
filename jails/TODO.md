TODO:
- make quad9 default resolver for jails and host
- make sure jails use latest from ports
- OBSOLETE (2026-09, asgard decommissioned/hardware sold): "make sure mnemonic/asgard
  can hand over to each other", "authdns should be served by both asgard and mnemonic",
  "assure asgard mirrors the IPs for workload in 172.16.2.0/24 and doesn't copy
  mnemonic's" — all three were about the two-host setup that no longer exists. mnemonic
  is now the only host, permanently; see jails/host-config/ansible/inventory.
- DONE (2026-08-09): tailscale subnet routing — host-level (`jails/tailscale/`), not a
  jail (Bastille/ocijail can't create a TUN interface either way, tested not assumed).
  mnemonic advertises 172.16.0.0/22 and its route is approved and active. No Caddyfile
  change was needed for LAN-only routes (immich, syncthing) — the subnet router SNATs
  tailnet traffic to its own LAN address by default, so it already matches the
  existing @lan guards. Split DNS + the AdGuard rewrite list are what actually gate
  reachability; see jails/tailscale/README.md's "The DNS half" section.
- immich exposure: settled as LAN-only for now, NOT public (see jails/immich/README.md).
  Note podman on FreeBSD is rootful-only either way — the thing that was rejected is
  `--privileged`, which is only needed for GPU transcoding. If immich ends up genuinely
  unreachable from the WAN, that trade is worth revisiting.
- add svg logo of 🐒 (maybe use: https://www.toolsrail.com/emoji-tools/svg-emoji-generator.php) to use for bimi logo on xs4some.nl
