# Security hardening plan and dry-run results

## Plan

1. Baseline live containers: runtime user, capabilities, root filesystem, seccomp
   state, mounts, networks, ports and resource limits.
2. Launch disposable Podman containers with synthetic volumes and no published ports.
3. Apply the least-privilege controls independently:
   - `no-new-privileges`;
   - all capabilities dropped;
   - only `CHOWN`, `SETUID` and `SETGID` restored for images whose entrypoint must
     initialize volume ownership and drop to their service UID;
   - read-only root filesystem with `/tmp` and `/run` tmpfs;
   - CPU and memory limits;
   - no host data.
4. Require healthy services and prove the root filesystem rejects writes while
   required `/tmp` and data writes still work.
5. Apply one service class at a time after every disposable check passes.

## Baseline

The live Debian rootless Podman host had:

- default seccomp enabled;
- no `no-new-privileges`;
- 11 capabilities on every inspected container:
  `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `FSETID`, `KILL`, `NET_BIND_SERVICE`,
  `SETFCAP`, `SETGID`, `SETPCAP`, `SETUID`, `SYS_CHROOT`;
- writable container root filesystems;
- no memory or CPU limits;
- host networking on Caddy, mail and Telegraf;
- a broad Telegraf host root mount.

## Disposable dry-run evidence

The hardened compose model renders successfully and uses no production ports or
application data.

The following services reached `healthy` under the hardened profile:

- Vaultwarden: zero added capabilities;
- Pocket-ID: entrypoint bootstrap capabilities only;
- VictoriaMetrics: zero added capabilities;
- Grafana: entrypoint bootstrap capabilities only;
- Syncthing: entrypoint bootstrap capabilities only.

They were configured with read-only roots, `no-new-privileges`, memory/CPU
limits and no published ports. This demonstrates that the main web, database,
metrics and sync service classes tolerate the intended controls.

Focused disposable checks then completed:

- Radicale served HTTP, permitted writes as UID 2999, and rejected root writes with
  only `SETUID` and `SETGID`; production also restored its authenticated 207
  CalDAV responses.
- Redis answered PING/set/get under the hardened profile; production AOF state
  remained usable and healthy after recreation.
- Telegraf ran with zero capabilities and only `/proc`, `/sys`, `/etc` host mounts;
  live host and router metrics continued arriving.
- Filen ran with zero capabilities and a read-only root; two-way sync completed.
- vdirsyncer ran with zero capabilities and a read-only root; all five pairs
  discovered and synchronized, HomeCtrl fetched successfully, and its state survived
  recreation.

Production now uses `no-new-privileges`, reduced capabilities and resource limits
for every container. Caddy, Vaultwarden, Pocket-ID, VictoriaMetrics, Grafana,
Syncthing, Radicale, Redis, Telegraf and Filen also use read-only roots.
The vdirsyncer worker also uses a read-only root with no capabilities.

The separate mail read-only disposable test passed. Mail ran with a read-only
root, `no-new-privileges`, one CPU, 1 GiB and exactly the existing eight
capabilities. It used writable mounts only for:

- generated Postfix, Dovecot and Unbound configuration under `/run/mail-config`;
- `/run`, `/tmp`, `/var/lib/dovecot` and `/var/lib/postfix`;
- the persistent Postfix queue at `/var/spool/postfix`;
- Rspamd state and logs;
- Dovecot Maildirs, getmail state and TLS material.

The test proved authenticated IMAPS, ManageSieve greeting, authenticated SMTP
submission, Rspamd milter connectivity, actual local LMTP delivery and rejection
of a root-filesystem write. An external message remained at the same Postfix
queue ID after a container restart, proving that deferred mail survives.

Production mail now uses that tested layout. On 2026-12-09 it was migrated from
the old writable container layer after a stopped-container snapshot was taken at:

```text
/home/debian/homelab/linux/backups/mail-readonly-pre-20261209-174436.tar.gz
```

The managed Linux play recreated mail successfully, restored the existing IMAPS
folders and getmail state, and passed TLS, IMAP, submission and ManageSieve
checks after a further production restart. The repeatable disposable test is:

```sh
cd linux/hardening
./test-mail-readonly.sh
```

## Proposed production rollout

The next production work is:

1. Split bridge services into frontend/backend networks in a separate change.
2. Revisit PID limits after upgrading the Podman Compose provider; Debian's 1.3.0
   leaves `PidsLimit=0` despite accepting the Compose field.

## Validation after each production change

```sh
podman inspect SERVICE \
  --format 'caps={{json .EffectiveCaps}} readonly={{.HostConfig.ReadonlyRootfs}} security={{json .HostConfig.SecurityOpt}} memory={{.HostConfig.Memory}} cpu={{.HostConfig.NanoCpus}}'

podman exec SERVICE sh -c 'test ! -e /hardening-write-test && \
  ! touch /hardening-write-test && touch /tmp/hardening-write-test'
```

Application-specific checks:

```sh
cd linux
./scripts/smoke-test.sh
./scripts/smoke-mail.sh
./scripts/verify-restore.sh
```

Also restart each container and repeat health/configuration checks. Keep the previous
image digest and a data-directory backup available until a complete reboot has been
verified.
