TODO:
- make quad9 default resolver for jails and host
- make sure jails use latest from ports
- make sure midgard/asgard can hand oover to each other
- authdns should be served by both asgard and midgard
- assure asgard mirror the IPs for workload in the 172.16.2.0/172.16.2.255 range. And not copy IPs from midgard
- DONE (2026-08-09): tailscale subnet routing — host-level (`jails/tailscale/`), not a
  jail (Bastille/ocijail can't create a TUN interface either way, tested not assumed).
  Both hosts advertise 172.16.0.0/22; midgard's route is approved and active, asgard's
  was approved in the admin console but as of 2026-09-06 its route still isn't
  propagating to peers — a control-plane sync lag, not a config error; recheck, and
  try restarting tailscaled on asgard if it's still stuck. No Caddyfile change was
  needed for LAN-only routes (immich, syncthing) — the subnet router SNATs tailnet
  traffic to its own LAN address by default, so it already matches the existing @lan
  guards. Split DNS + the AdGuard rewrite list are what actually gate reachability;
  see jails/tailscale/README.md's "The DNS half" section.
- immich exposure: settled as LAN-only for now, NOT public (see jails/immich/README.md).
  Note podman on FreeBSD is rootful-only either way — the thing that was rejected is
  `--privileged`, which is only needed for GPU transcoding. If immich ends up genuinely
  unreachable from the WAN, that trade is worth revisiting.
- add svg logo of 🐒 (maybe use: https://www.toolsrail.com/emoji-tools/svg-emoji-generator.php) to use for bimi logo on xs4some.nl
