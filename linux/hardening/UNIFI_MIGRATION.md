# UniFi migration trial

## Goal

Restore the latest Network Application `.unf` backup into a disposable
LinuxServer UniFi 10.6.109 + MongoDB 8.0 controller without connecting real APs.

The trial uses loopback-only ports and disposable Podman volumes. It does not
change production Inform Host, DHCP option 43, DNS, Caddy or AP state.

## Pinned candidates

- `lscr.io/linuxserver/unifi-network-application:10.6.109-ls158`
- `docker.io/library/mongo:8.0.38`

The UniFi backup archive currently contains a 10.6.109 `.unf`, so the trial uses
the same controller version family.

## Disposable checks

1. Start MongoDB with authenticated users for UniFi's database, audit, restore and
   statistics databases. Keep port 27017 private to the Compose network.
2. Start UniFi with a fresh `/config` volume and no real AP access.
3. Prove both roots reject writes, capabilities remain minimal, MongoDB is healthy,
   and UniFi's `/status` endpoint is available.
4. Restore the newest `.unf` through the first-run wizard.
5. Verify:
   - controller version;
   - all expected APs, sites, WLANs, VLANs, users and settings;
   - stored Inform Host value;
   - current device adoption records;
   - a newly generated `.unf` backup.
6. Restart both containers and repeat the checks.

## Production cutover gates

Do not cut over until:

- the disposable `.unf` restore and restart both pass;
- production backup has been refreshed immediately before migration;
- Caddy, Linux ports and rollback address checks pass without AP changes;
- Inform Host, DHCP option 43 and AP connectivity have a written rollback;
- every AP is Online and clients authenticate after cutover.

## Trial command

```sh
cd linux
./hardening/run-unifi.sh
```

The UI is available at `https://127.0.0.1:18443`.

## Trial result (2026-12-09)

Passed:

- MongoDB 8.0.38 initialized authenticated UniFi databases without publishing port
  27017.
- UniFi 10.6.109 started with a read-only root, `no-new-privileges`, 3 capabilities
  and a 2 GiB limit.
- The latest 4.2 MiB `.unf` backup (`autobackup_10.6.109_20261205...`) uploaded
  and restored through the same endpoint used by the setup UI.
- Restored data contained:
  - 2 sites;
  - 2 adopted U7NHD access points and 1 Flex Mini switch;
  - 3 WLANs;
  - 39 settings.
- Restored Inform Host is `10.20.0.22`.
- Autobackup remained enabled with its existing schedule and retention.
- MongoDB and UniFi restarts preserved all restored state.
- Both roots rejected writes and MongoDB remained private to the Compose network.

Required read-only setup:

- LinuxServer does not run its migration helper on a read-only root, so
  `system.properties` must be rendered before startup and mounted at both expected
  paths.
- `PUID`/`PGID` are not applied by LinuxServer in read-only mode; the data, log and
  run volumes must be initialized to the image's service UID/GID.
- The same host directory must be mounted at both `/config/{data,logs,run}` and the
  corresponding `/usr/lib/unifi/{data,logs,run}` path. A read-only root prevents the
  image from creating its normal symlinks; separate volumes split setup state and
  lose restored identity on restart.

Shutdown validation:

- The LinuxServer image still needs Podman to force-stop it after the normal
  10-second SIGTERM timeout.
- With the shared state mounts and a finalized setup, that force-stop is safe: a
  full container restart retained all 3 devices, 3 WLANs, the local admin and
  Inform Host.
- Do not grant `CAP_KILL`; the production boundary is the persistent UniFi/Mongo
  data, not a capability-bearing supervisor.
- Readiness checks `.meta.up == true`, not just an HTTP 200 while Network
  Application is still starting.

## Production rollout (2026-12-10)

Production now runs the `unifi` and `unifi-db` pair with authenticated MongoDB
8.0, read-only roots, a private database network and the three trialled UniFi
capabilities. The `.unf` restore yielded 2 sites, 3 devices and 3 WLANs. Both APs
and the Flex Mini report fresh `last_seen` values to the Linux controller, Inform
Host is `172.16.31.1`, Caddy serves the public TLS hostname, and the nightly backup
has a post-cutover `.unf`.

`system.properties` is writable inside the shared UniFi data volume so UniFi can
atomically persist its initialized/setup marker, while the container root remains
read-only.

The final Caddy route is LAN-only. Device discovery uses DHCP option 43 at
`172.16.31.1`, with a temporary DNAT bridge from the old `10.20.0.22:8080` address
until every device has permanently learned the new Inform Host.

## Rollback

There is no FreeBSD rollback controller. Restore the previous Linux `.unf` through
`linux/unifi/restore-backup.sh`, restart UniFi, and verify all three devices before
removing the old-address DNAT. AP data-plane service continues while the controller
is unavailable.
