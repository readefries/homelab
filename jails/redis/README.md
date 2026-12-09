# redis

Job queue and cache for [Immich](../immich/README.md). Nothing else uses it.

**Status: deployed on the retained FreeBSD `edge` host for Immich.** A separate
Redis instance serves the Linux Podman stack; see `linux/compose.yaml`.

> **Do not remove `daemonize`, `pidfile` or `dir` from `redis.conf.j2`.** This file
> replaces the one the FreeBSD port ships, and the port's rc.d script greps for a pidfile
> that redis only writes when daemonized — its own header says "For correct script working
> please update pidfile entries". Without them redis serves traffic perfectly while
> `service redis status` reports "not running", which silently breaks this role's
> restart-on-config-change path and makes `check-jails.sh` report a jail as down that
> isn't. Found exactly that way on first deploy.

## Why this is a jail and not a container

Immich's upstream stack runs redis as a fourth container, and
`ghcr.io/daemonless/redis` exists and works (it was used during the Phase 0 spike). It
is a Bastille jail here anyway:

- FreeBSD ports has redis natively (`redis-8.8.1`), and the daemonless image is
  literally that same package in a container — its tags are `*-pkg-latest`. Identical
  software, so there is nothing to lose.
- It drops mnemonic's container count from three to two, which is a real reduction in
  exposure to a runtime whose own pkg-message says "evaluation and testing purposes
  only".
- It costs a three-line Bastillefile, which is the pattern every other service in this
  repo already follows. `mqtt` is effectively the same shape: a broker on its own jail
  IP.

## Placement and addressing

Used to run on both hosts, like `web` — so `redis_jail_ip` lives in `host_vars`
(`172.16.3.18` on mnemonic; asgard's `172.16.2.18` counterpart is gone with its
2026-09 decommission) rather than `group_vars`.

There is no failover story to coordinate, because there is no state worth failing over:
whichever host currently runs the Immich stack talks to its own local copy. That is also
why the Immich stack script passes `REDIS_HOSTNAME={{ redis_jail_ip }}` — a host_vars
value, so it always resolves to the local jail.

## State: none worth keeping

Persistence is **off** (`save ""`, `appendonly no`). This holds BullMQ job state for
Immich, and every job in it is re-derivable from the library plus the database — a lost
thumbnail job simply gets re-queued. Consequences, all intentional:

- **Not in `backup_jobs`.** Nothing to back up.
- **Not replicated.** Not under `zroot/immich`, so `zfs snapshot -r` never sees it.
- **A restart loses queued jobs.** Re-run the relevant job from Immich's admin UI
  (Administration → Jobs) if something looks unprocessed afterwards.

`maxmemory 256mb` with `maxmemory-policy noeviction` so a runaway backlog cannot eat the
jail, and so redis errors rather than silently dropping jobs — which is the behaviour
BullMQ expects.

## Auth

`requirepass` from the vault (`immich_redis_password`), passed to Immich as
`REDIS_PASSWORD`. Combined with binding to the jail's own address, that means an
unauthenticated LAN client cannot reach the queue even though the jail address ARPs on
the LAN like every other shared-IP jail here.

## Deploy

```sh
ansible-playbook -i inventory site.yaml --tags redis
```

## Runbook

```sh
# is it up?
bastille cmd redis service redis status

# talk to it (password from the vault)
bastille cmd redis redis-cli -h <redis_jail_ip> -a "$PASS" ping

# what does Immich have queued?
bastille cmd redis redis-cli -h <redis_jail_ip> -a "$PASS" keys 'bull:*'
```

If Immich reports Redis connection errors, check in this order: the jail is running, the
`bind` line matches this host's `redis_jail_ip` (it is rendered per host — a stale value
after a renumber is the likely cause), and the password matches what the Immich stack
script was rendered with.
