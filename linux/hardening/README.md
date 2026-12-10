# Container hardening dry run

Run from the repository:

```sh
cd linux
./hardening/run.sh
```

The harness launches seven disposable containers with separate data under
Podman-managed `homelab-hardening-test_*` volumes. It uses no production data and
publishes no ports. The harness removes disposable containers but retains the isolated
volumes for inspection; remove them explicitly only after reviewing the test result.

Run the separate mail root-filesystem test with:

```sh
./hardening/test-mail-readonly.sh
```

It verifies authenticated IMAPS, submission and ManageSieve, Rspamd milter
connectivity, LMTP delivery, a root write denial, and Postfix queue persistence
across a restart. Production data and ports are not mounted or published.

For the UniFi migration, run:

```sh
./hardening/run-unifi.sh
```

The UniFi trial and restore results are documented in
[`UNIFI_MIGRATION.md`](UNIFI_MIGRATION.md). It restores a production `.unf` only
into disposable Podman volumes.

The first dry run targets controls supported by rootless Podman:

- `no-new-privileges`
- all capabilities dropped
- read-only root filesystem
- writable `/tmp` and `/run` only through tmpfs
- memory and CPU limits
- no published ports
