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

Open issue:

- The pinned LinuxServer image does not exit after SIGTERM, SIGINT or SIGQUIT. Both
  read-only and writable-root trials required Podman SIGKILL after 45-120 seconds.
  This does not corrupt the external MongoDB in the test, but production migration
  remains gated on a graceful UniFi stop wrapper or an explicitly accepted and
  documented force-stop strategy.

## Recommended implementation

Add a production `unifi` and `unifi-db` pair only after resolving the stop behavior.
Use a private backend network, authenticated MongoDB 8.0, read-only roots,
pre-rendered `system.properties`, a persistent UniFi data/backups bind, and a
root-managed preparation task that fixes package-volume ownership.

## Rollback

Before the real cutover, retain the FreeBSD controller and its data unchanged.
Rollback consists of resetting Inform Host and DHCP option 43 to the old
controller address and restarting that controller. AP data-plane service continues
while the controller is unavailable.
