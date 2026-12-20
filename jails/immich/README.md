# Immich

> **Moved to the edge VPS (2026-12-02)**, without the machine-learning container (the
> edge has 4 vCPU / 8 GB; smart search and face detection are off, and the admin UI's
> Machine Learning setting must be switched off so the server stops trying the old
> URL). The server and Postgres run as podman containers on the edge (`--network=host`),
> reached by the ingress jail on `10.20.0.12`, an address the host owns on `bastille0`
> (`immich_alias_if`/`immich_jail_ip` in `host_vars/edge.yaml`). Redis is a jail at
> `10.20.0.16`. The data came over with `zfs send -R zroot/immich` (snapshots `@move1`,
> `@move2`). The library is backed up from the edge (`backup_sync_jobs` in
> `host_vars/edge.yaml`). mnemonic no longer exists, so rollback references to it
> and the historical host layout below are no longer executable.

**Status: deployed and serving on the FreeBSD `edge` host.** Immich **v3.4.2** is
available at **`byld.readefries.nl`** ("byld" = Frisian for image), with the job
queue in the edge `redis` Bastille jail and no ML container. The Phase 0 spike
(2026-08-07) is in `spike/RESULTS.md`. The planned move to **v4.0** (Postgres 19 /
VectorChord 1.5.0 migration, image bumps, `/cache` mount) is drafted in
[`upgrade-to-v4.md`](upgrade-to-v4.md).

> `photos.xs4some.nl` is a **transitional** second hostname on the same Caddy site block,
> kept only so clients configured before the 2026-08-09 rename keep syncing. Both hostnames
> are served directly rather than redirecting, because the Immich mobile app does not
> reliably follow a 301 on `/api` calls — a redirect would break backup instead of
> migrating it. Drop it from the block once every client is re-pointed.
>
> Unlike `xs4some.nl`, **`readefries.nl` has no address wildcard**, so `byld` needed a real
> record (a CNAME to `mnemonic`). At the time that meant hand-editing the zone on
> authdns's primary (retired 2026-09, along with DNSSEC-signing it there) — now it means
> whatever the current DNS provider's update flow is.
>
> **Deploying the Caddy route before that record had propagated cost an afternoon.** Let's
> Encrypt validates from several vantage points and its *secondary* validation hit a
> nameserver that did not have the record yet, so issuance failed even though Caddy
> served the challenge correctly — and Caddy's in-memory backoff meant a `reload` never
> retried. A `restart` fixed it in one attempt. The full write-up and the correct ordering
> live in [`jails/ingress/README.md`](../ingress/README.md#adding-a-new-hostname-let-dns-propagate-first);
> read it before adding any further hostname under `readefries.nl`.

### One thing was NOT done: the ML endpoint was never wired up

`immich-ml` ran on asgard and answered `/ping`, but **Immich never called it** — its
model cache stayed empty and its log never went past container start (confirmed live
2026-09-19: container `exited`, last activity a restart on 2026-08-15, no inference
request ever logged). Machine Learning URLs live in the database (system config), so no
role can set them:

> Administration → Settings → Machine Learning → **Machine Learning URLs** →
> `http://172.16.3.21:3003` (was `http://172.16.2.17:3003` on asgard)

Until that is set, Immich uses its default `http://localhost:3003`, which does not exist on
mnemonic — so **smart search and face detection are silently doing nothing**. The setting
takes a list, so a local fallback can sit alongside it. Re-run Administration → Jobs →
Smart Search / Face Detection afterwards to backfill anything ingested in the meantime.
**Don't repeat the miss this time** — the asgard-to-mnemonic move is a good moment to
actually set this, since it was never done in the first place.

### What the first deploy cost — four real bugs

All four are fixed; recording them because three were invisible until something ran.

1. **`redis/bastille` was missing from the Bastillefile sync list** in `bastille-install`,
   so `bastille template redis` pointed at a path nothing created.
2. **`jail-address` required `ja_ip6`.** Its own docs say pass `""` for IPv4-only, but line
   52 was the one reference without a `| default('')`, so simply omitting it aborted the
   play. Both the caller and the role were fixed.
3. **The rendered `redis.conf` dropped `daemonize`/`pidfile`/`dir`.** It replaces the
   port's config, whose rc.d script greps for a pidfile that redis then never writes.
   Redis served traffic fine while `service redis status` reported "not running" — which
   also silently broke the role's restart-on-config-change path and would have made
   `check-jails.sh` report a lie.
4. **`REDIS_PASSWORD` was never passed to the server.** `jails/redis/README.md` documented
   it; `immich-stack.sh.j2` didn't implement it. The server crashlooped under s6 with
   `NOAUTH Authentication required`, surfacing as connection-refused on :2283 with nothing
   pointing at redis.

Plus one idempotency bug: the parent dataset's `creates:` guard used its mountpoint, which
`canmount=off` means never exists on the standby — so the play failed on every re-run on
asgard. Guarded on `zfs list` instead.

### Exposure: LAN-only, deliberately

`photos.xs4some.nl` is in the ingress Caddyfile behind an `@lan remote_ip` guard (403
otherwise) — the same shape as the syncthing route, **not** the open shape used for
vaultwarden and caldav. Immich is a large Node/TypeScript app with a correspondingly
large dependency tree, and here it runs as root in a runtime whose own pkg-message says
"evaluation and testing purposes only". Its own login is not a trust model worth putting
on the WAN by itself.

TLS still works normally: `*.xs4some.nl` already wildcards to the public IP, WAN 80/443
already reach the ingress jail, and the apex `CAA 0 issue "letsencrypt.org"` covers
subdomains. The `403` catch-all does **not** break ACME — Caddy inserts the HTTP-01
challenge handler ahead of site routes, and TLS-ALPN-01 completes during the handshake
before any HTTP routing exists. `syncthing.xs4some.nl` is the working precedent.

To reach it from outside the LAN: WireGuard on the router (`router/rb5009-wireguard.rsc`).
Its clients (`172.16.30.0/24`, or the `/48` over IPv6) are in the `@lan` matcher and use
the `dns` jail as resolver, so the AdGuard rewrite gives them the internal address.

> **Keep WAN 80/443 open even if access goes VPN-only.** Closing them kills both
> HTTP-01 and TLS-ALPN-01, and renewal then fails ~60 days later with nothing watching for
> it. DNS-01 is an awkward escape hatch here: the zone's master is NSD, which has no
> RFC 2136 dynamic update support, so no stock Caddy DNS plugin can write the record.
> Port exposure and service reachability are separate controls — don't collapse them.

## Why this jail looks nothing like the others

Every other service here works because FreeBSD ports has a real package and the
Bastillefile is three lines: `PKG foo`, `SYSRC foo_enable=YES`, `SERVICE foo restart`.
Immich has no such package, and neither do two of its hard dependencies:

- **VectorChord (`vchord`)** — a Rust PostgreSQL extension with no FreeBSD port. This
  is not optional and not skippable: the Immich server version-checks the extension at
  startup and refuses to boot without a compatible one. `pgvector` alone *is* in ports
  (`postgresql18-pgvector`) and is *not* sufficient — VectorChord depends on it, not
  the other way round.
- **onnxruntime** for machine learning — this one has since landed in ports
  (`onnxruntime-1.27.0`, `py312-onnxruntime-1.27.0`), so it is no longer a blocker on
  its own. VectorChord and Immich itself still are.

Immich upstream supports Docker and nothing else. There is no native install target to
package against, so the `PKG` pattern has nothing to point at.

The option actually taken here is **[daemonless.io](https://daemonless.io/images/immich/)**,
which publishes *native FreeBSD* OCI images (not Linux images, no emulation layer) for
the whole stack — server, postgres with pgvector + VectorChord, ML with a FreeBSD
onnxruntime wheel, redis. They run as jails via `ocijail` under Podman.

Three things about that are worth saying out loud before anyone gets attached to it:

1. **This is not Bastille.** Podman becomes a second jail runtime on these hosts,
   sitting alongside Bastille and managed separately. That is a real cost, paid
   knowingly.
2. **Podman is flagged experimental in FreeBSD ports** and is rootful-only — the pkg
   message says "evaluation and testing purposes only".
3. **Single-maintainer image registry.** `ghcr.io/daemonless/*` is one person's build
   pipeline, and it holds the photo library. Tags are pinned (below) partly for
   Immich's own breaking migrations and partly for this. Mitigating slightly: the
   images carry sigstore attestations, and the project tracks upstream closely rather
   than lagging (3.1.0 and release candidates published as of 2026-08).

The alternatives were weighed and rejected: hand-porting VectorChord + onnxruntime +
the server build into a Bastille jail is a permanent job against a monthly-releasing
upstream (see `pkg_branch_exclude_jails` in `group_vars` for what one hand-built
binary already costs us on vaultwarden), and a Bastille Linux jail (`bastille create
-L`) has nothing to install inside it since Immich has no non-Docker Linux install
either.

## Layout — note the missing Bastillefile

`jails/README.md` documents every service directory as
`{README.md, bastille/Bastillefile, files/}`. **This one has no Bastillefile**, because
there is no Bastille jail to template. That README's layout section now records the
exception explicitly, so it is documented rather than just present.

```
jails/immich/
  README.md          # this file
  upgrade-to-v4.md    # draft plan for the 3.4.2 -> 4.0 upgrade (PG 19 migration etc.)
  spike/             # Phase 0 gate — preflight checks + what was actually verified
  upstream/          # drafted reports for daemonless + ocijail (see "Upstreaming")
```

There is no `files/` and no `compose/` here. Everything runnable lives in the Ansible
roles instead, because all of it needs `group_vars` rendered into it:

| Where | What |
|---|---|
| `roles/podman-host/` | the container runtime, both hosts |
| `roles/immich/` | `immich-stack.sh.j2` (postgres + server) + its rc.d script |
| `roles/immich-ml/` | `immich-ml.sh.j2` + rc.d script + the pf rules restricting :3003 |
| `roles/redis/` | the job-queue Bastille jail (`jails/redis/`) |

`compose/` was dropped rather than deferred: the stack is driven by plain `podman run`,
because the FreeBSD jail annotations are load-bearing (postgres does not start without
`allow.sysvipc`) and compose's support for them is unverified, whereas these exact
invocations were verified end to end in the spike.

## Architecture

| Piece | Host | Address | Notes |
|---|---|---|---|
| `immich-server` | edge (only host) | `10.20.0.12:2283` | reached by the ingress jail on the same host |
| `immich-postgres` | with the server | **must be pinned to** `127.0.0.1:5432` | PG 18, pgvector 0.8.2 + VectorChord 0.5.3 (v4 moves to PG 19 / VC 1.5.0, see `upgrade-to-v4.md`) |
| redis | edge | `10.20.0.16:6379` | job queue; Bastille jail, see below |
| `immich-ml` | — | — | **disabled on the edge** (4 vCPU / 8 GB can't take it); smart search / face detection off |

### Networking: host mode, no pf changes

All containers run with `--network=host`. This was the single best outcome of the
spike: podman's port publishing on FreeBSD needs `cni-rdr` pf anchors, an outbound NAT
rule and `net.pf.filter_local=1`, and **none of that is required**. The whole stack was
verified with `/etc/pf.conf` untouched.

Reachability comes from the `bastille0` alias (`immich_alias_if`/`immich_jail_ip` in
`host_vars/edge.yaml`) instead — the ingress jail on the same host proxies to
`10.20.0.12:2283`, and nothing is published on the public interface (pf drops inbound
2283). Historically this was an `rge0` alias with cross-host proxying while the stack
was split across asgard/mnemonic; that layout is gone.

The cost is that host networking gives every container the host's addresses, so
**postgres and redis must be explicitly bound to loopback** — postgres defaults to
`listen_addresses = '*'` and was observed exposed on the LAN during the spike. Likewise
`immich-ml` listens on `0.0.0.0:3003` with no authentication and must be restricted to
the immich hosts (the `immich-ml` role's pf rules do this dynamically off
`immich_hosts`, so this held automatically across the asgard-to-mnemonic move).

If published ports are ever needed anyway, `spike/RESULTS.md` records the pf ordering
trap: appending podman's block at EOF makes `pfctl -f` **fail outright**, because our
`pf.conf` ends in the AUTHDNS filter rules and translation cannot follow filtering.

### Redis: a Bastille jail, not a container

The daemonless redis image is literally the FreeBSD redis package in a container, and
ports has `redis-8.8.1` natively — same software either way. Running it as an ordinary
three-line Bastille jail drops mnemonic's container count from three to two and keeps a
piece of the stack in the well-understood runtime. Redis holds only the ephemeral job
queue, so it needs no failover coordination.

### Why ML is a separate container

`immich-ml` is the only stateless piece of the stack — the server POSTs images to it
over HTTP and the only local state is a ~1 GB HuggingFace model cache, which is
regenerable. It is also the RAM hog (2–4 GB) and is CPU-only on FreeBSD (no GPU
acceleration exists for this platform — see [[immich-gpu-passthrough-dead-end]] in
memory / the GPU investigation further down this file for why).

**Formerly split onto asgard** for exactly this RAM-hungriness: asgard had ~27 G free
RAM against mnemonic's ~14 G, while mnemonic had the disk (1.7 T vs 887 G), so the
memory-hungry stateless piece went to the host with memory. **Now co-located on
mnemonic** (2026-09) since asgard is being decommissioned (hardware sold) — mnemonic's
RAM is mostly ZFS ARC (elastic, reclaimable under pressure), so the 2-4 G container is
not expected to cause real contention with postgres/the server during import bursts,
just a possibly lower ARC hit rate while it runs.

Configured via Immich's admin **Machine Learning URLs** setting, which takes a list —
so a local fallback entry can stay alongside `http://172.16.3.21:3003`. **This was
never actually set even when ML ran on asgard** (see "One thing is NOT done" above) —
set it as part of this move, don't assume it carries over.

### The floating `.17`

`immich_jail_ip` is a **single `group_vars` value that follows the active host**,
configured as an rge0 alias only on whichever host is currently running the stack.

This looks like it violates the "jails on both hosts need per-host addresses" rule in
`group_vars/all/vars.yaml`, and it doesn't: that rule exists because two hosts
simultaneously aliasing one address is a duplicate-address conflict on the LAN. Here
only ever *one* host holds it. The precedent is already in the repo — `carp_vip`
(`172.16.3.5`) is a floating address parked in mnemonic's `.3` range (authdns used to
have its own second one, `.6`, retired along with that role). Same idea, moved by
Ansible instead of by CARP.

The payoff is that **the ingress Caddyfile never changes on failover**. Both hosts'
Caddy already render `reverse_proxy {{ immich_jail_ip }}:2283` from the same
`group_vars` value, so a promote touches placement and nothing else.

The hard rule that comes with it: **both hosts must never hold the alias at once.**
`immich_active_host` is the single source of truth for that.

`immich_ml_ip` (`172.16.3.21`) is *not* floating — it's an ordinary single-host
`group_vars` value regardless of which host it's pinned to. It no longer mirrors
`immich_jail_ip`'s last octet (`.17`) the way it did when the two lived on separate
hosts' `.2`/`.3` slices — `.17` is already taken on mnemonic's `.3` range, so it took
the next free slot (`.21`) instead.

### Immich has no HA story

Worth stating plainly so nobody designs against a promise that isn't there: there is no
active/active. One server, one database, one library. CARP cannot help the way it does
for `ingress`/`dns` — this is the same reasoning the inventory already spells out for
vaultwarden/syncthing/caldav, just with a great deal more data. The target is a **warm
standby with a bounded RPO**, not failover.

## Storage

```
zroot/immich              canmount=off        # parent exists to make -r snapshots atomic
  zroot/immich/library    recordsize=1M atime=off
  zroot/immich/pgdata     recordsize=16K logbias=throughput
zroot/immich-cache        # ML models — deliberately OUTSIDE zroot/immich
```

The parent/child split is load-bearing, not tidiness. `zfs snapshot -r zroot/immich@x`
is atomic across children, so the database snapshot and the library snapshot are the
same instant. Without that you can replicate a DB that references assets whose files
never arrived, and Immich renders those as broken. `immich-cache` sits outside the
parent precisely so `-r` never picks it up — it is regenerable and must never be
replicated or backed up.

Historical: asgard used to carry the same `zroot/immich` tree as a receive-only
replication target (`readonly=on`). Both asgard and mnemonic are gone (2026-12) —
the edge is the **only** host, so there is no replica anymore and the Filen backup
below is the only second copy of the library.

## Replication (Phase 6) — DONE 2026-08-09, **HISTORICAL since 2026-12**

The zrepl warm-standby replica onto asgard worked as described below, but both
standby hosts are gone: the edge is a single host now and **nothing replicates
`zroot/immich` anymore**. Kept for the record (promote runbook, verified zfs property
behavior); the data-safety net today is the Filen backup in the next section.

`sysutils/zrepl` 0.7.0, in **pull mode from the standby**. Pull-from-target is zrepl's own
recommended direction (a compromised source cannot reach into the replica), and one Go
binary that owns snapshot/send/prune scheduling matches the reasoning that put rclone
in the `backup` jail instead of the Node filen-cli.

Recursive snapshots of `zroot/immich` at 15 min, pulled at 15 min. The replica stays
`readonly=on` (enforced by a `recv` property override) and the standby stack stays
**stopped** — postgres must never open a dataset that is still receiving. That is enforced
independently by the immich role setting `immich_enable=NO` on the standby.

The `zrepl` role runs on `immich_hosts` and derives source vs puller from
`immich_active_host`, so a promote remains a single variable flip. It deliberately has no
inventory group of its own — that would be another entry for
`alerting_non_bastille_groups`.

**Transport is mutual TLS, not `ssh+stdinserver`.** zrepl supports both, but the SSH
transport needs `PermitRootLogin` relaxed to `forced-commands-only` on the source, and
these hosts run `PermitRootLogin no`. TLS keeps that posture and stays self-contained. Each
host holds a cert signed by a shared CA, so a promote needs no new certificate — the sides
simply verify a different CN. **The CA private key is not vaulted, on purpose**: nothing
outside these two hosts trusts it, so it is cheap to regenerate, unlike the DNSSEC keys
which are published at the registrar. To roll it, delete the `*.crt`/`*.key`/`*.csr` on
**both** hosts and re-run — partial deletion is the one thing that breaks, and it presents
as a replica that quietly stops advancing.

### Verified on first run

- 21.9 G replicated, all four datasets, `readonly=on` on every received one.
- Snapshots land across `library`, `pgdata` and `config` at the **same instant** — the
  atomicity the parent/child split exists for.
- Source unaffected: library still writable, both containers up, site still serving.
- `check-zrepl.sh` (below) confirmed to both stay silent when healthy and fire when stalled.

> **Trap, cost one failed run:** zrepl 0.7 refuses to create the intermediate placeholder
> dataset unless `recv.placeholder.encryption` is set, failing with *"placeholder filesystem
> encryption handling is unspecified in receiver config"* — and nothing replicates at all.
> It is set to `off` because every dataset on both hosts is unencrypted (verified). If the
> pool ever gains native encryption this must be revisited deliberately; `inherit` would
> silently tie the replica's encryption to whatever the sink's parent happens to be. Note
> that encrypting the source would also let zrepl use **raw sends**, so the replica would
> hold ciphertext it cannot read — which strengthens the containment argument for pull mode.

### The dead-man's-switch

`check-zrepl.sh`, deployed by the `alerting` role to the **standby only** (that is where the
replica is), every 30 min. It does not check that zrepl is running or that datasets exist —
it checks the one thing that proves replication is alive: **that a new snapshot has arrived
recently**. That single test covers the daemon being down, certs expiring, the source
having stopped snapshotting, a network partition, and a full pool, all of which present
identically as "nothing new arrived". Threshold `zrepl_max_snapshot_age_hours: 3` — about
six missed cycles at a 15 min cadence.

### Why NOT postgres streaming replication

It is the obvious addition and it makes things worse. It would put the database seconds
behind while the library is minutes behind, so a failover lands on a database that
knows about photos whose files never replicated. A *consistent* 15-minutes-ago beats an
*inconsistent* 10-seconds-ago. Revisit only if the library and DB ever move to shared
storage.

### Where the replica actually lives

zrepl mirrors the **source's full dataset path** under `root_fs`, so the replica is *not*
a drop-in `zroot/immich`:

```
zroot/zrepl-sink                        canmount=off, mountpoint=none  (created by the role)
zroot/zrepl-sink/zroot                  placeholder — invented by zrepl, matches nothing upstream
zroot/zrepl-sink/zroot/immich           readonly=on  (local)
zroot/zrepl-sink/zroot/immich/library   readonly=on  (local)
zroot/zrepl-sink/zroot/immich/pgdata    readonly=on  (local)
zroot/zrepl-sink/zroot/immich/config    readonly=on  (local)
```

Two properties decide the whole promote, and they behave differently — both verified on
the real replica rather than assumed:

- **`mountpoint` is inherited** (`none`, from the sink). A `zfs rename` into `zroot/immich`
  therefore fixes mountpoints *by itself* — they re-inherit from `zroot` and resolve to
  `/zroot/immich/...` exactly like the source.
- **`readonly` is local**, set by the `recv` override. A rename does **not** clear it, and
  postgres will fail on a read-only pgdata. It must be explicitly inherited away.

### Promote runbook

**Still unexercised — this has not been drilled.** But unlike the previous version it is
built from the verified paths and property sources above, not from assumption. Do a drill
before you ever need it in anger.

```sh
# 1. mnemonic: stop serving.
ssh <former-host> 'sudo service immich stop'  # historical, host no longer exists

# 2. asgard: final pull, then stop replicating so nothing writes while you move datasets.
ssh asgard 'sudo zrepl signal wakeup immich_pull'   # wait for state=done
ssh asgard 'sudo service zrepl stop'

# 3. asgard: clear the empty placeholder the immich role created. VERIFY it is empty
#    first — this is the one destructive step in the list.
ssh asgard 'zfs list -o name,used zroot/immich && sudo zfs destroy zroot/immich'

# 4. asgard: move the replica into place. Mountpoints resolve by inheritance; readonly
#    does not, hence the second command. -r matters: every child carries its own local
#    readonly=on.
ssh asgard 'sudo zfs rename zroot/zrepl-sink/zroot/immich zroot/immich'
ssh asgard 'sudo zfs inherit -r readonly zroot/immich && sudo zfs mount -a'
ssh asgard 'zfs get -r -o name,property,value readonly,mountpoint zroot/immich'  # confirm

# 5. Flip the variable and re-run. This moves the floating alias, enables the stack on
#    asgard, disables it on mnemonic, and swaps the zrepl source/puller roles with it.
#    immich_active_host: asgard   <- group_vars/all/vars.yaml
ansible-playbook -i inventory site.yaml --tags immich,zrepl,alerting
```

**The Caddyfile does not change** — both hosts render `reverse_proxy {{ immich_jail_ip }}`
from the same floating value, which is the entire point of that design.

#### What the runbook does not clean up

After a promote, **mnemonic still holds the original `zroot/immich`** with the full library.
It is stale from the moment asgard starts serving, and nothing removes it — the immich role
does not delete data, deliberately. Keep it as a safety copy until asgard's replica of the
*new* direction is confirmed healthy, then destroy it to reclaim the space. Until you do,
mnemonic carries both the stale tree and a new `zroot/zrepl-sink`.

Also note the backup jail lives on mnemonic (`backup_hosts`), so after a promote the Filen
sync's source mount goes empty. `jail-sync.sh`'s `min_entries` interlock catches that and
refuses rather than emptying the remote copy — but backups stop until asgard gets a backup
jail of its own. That gap is known and unresolved.

### The capacity trap (historical — no standby anymore)

While the standby existed, mnemonic's 1.7 T could grow past asgard's 887 G, at which
point replication simply stopped working. `check-zfs.sh` already alerts at 85% pool capacity so the acute case is
covered, but the chronic one is a decision that needs making before the library gets
big: cap it, add disk to asgard, or fall back to DB-only replication past the
threshold. (DB-only standby plus the Filen copy of the library is still a real recovery
path, just a much slower one.)

## Backup (Phase 7) — DONE 2026-08-09

**Replication is not backup.** zrepl faithfully copied an accidental deletion to the
standby (it existed until 2026-12); Filen is what recovers from mistakes and from
losing the box. Since the edge is now the only host, **Filen is again the only second
copy that exists** — which is why a verified-fresh Filen sync is a pre-flight item in
[`upgrade-to-v4.md`](upgrade-to-v4.md) before any image bump.

Implemented as a new job type in the `backup` role — `backup_sync_jobs` driven by
`jail-sync.sh`, alongside the existing tar-based `backup_jobs`. Full rationale in
[`jails/backup/README.md`](../backup/README.md). Runs daily at 01:00 to
`filen:/backups/immich`.

Two things came out different from the plan above:

**The separate `pg_dumpall` job turned out to be unnecessary.** Immich already runs its
own nightly dump *into the library tree* (`library/backups/immich-db-backup-<ts>-v3.1.0-
pg18.4.sql.gz`, ~18 MB), so one sync of the library captures photos and database together.
The linked caveat still holds and is the reason this matters — a filesystem-level copy of
postgres is explicitly unsupported for restore, so that `.sql.gz` *is* the restore path.
Only add a separate dump job if a 24 h DB RPO is too loose.

**A plain `rclone sync` would have been a mirror, not a backup.** It propagates deletions,
which reintroduces the exact trap the first paragraph warns about, one layer up. The job
uses `--backup-dir` so superseded files are versioned for 30 days instead of destroyed,
plus a `min_entries` interlock so an unmounted or failed-over dataset cannot empty the
remote copy.

### What is and isn't covered

Excludes `thumbs/**`, `encoded-video/**`, `upload/**` — measured, that is ~65% of the file
count for ~18% of the bytes, and Immich regenerates both from the originals. Backed up:
**6,343 objects / 17.6 GiB** of a 18,130 object / 21.5 GiB library.

**Filen headroom**, 120 GiB total. As of 2026-08-09 it holds 60.4 GiB, but most of that is
not competing with this: `Music/` 13.6 G, `Videos/` 9.7 G, `Documents/` 1.5 G, `eBooks/`
0.7 G are unrelated and staying. `Photos/` (24.9 GiB, 7,049 objects) is the pre-Immich
copy of the library and is to be deleted once migration is confirmed complete — so steady
state is ~53 GiB used / ~67 GiB free, not the ~42 GiB the transition briefly shows.

> **Ordering: do not delete Filen `Photos/` until this job has run and been verified.**
> Until then it is the only second copy of the library that existed — the zrepl standby
> is gone with mnemonic/asgard (2026-12), so since then the edge itself holds the only
> other copy. Peak usage during the overlap was ~78 GiB of 120, which fit.
>
> Also reconcile before deleting: `Photos/` is 24.9 GiB / 7,049 objects against the
> library's 17.6 GiB / 6,343. Immich *generates* `.xmp` sidecars, which inflates its own
> count rather than reducing it, so the gap more likely means something was never imported
> — check against `Videos/` in particular.

If the quota does fill, `rclone sync` exits non-zero, the heartbeat goes stale and
`check-backups.sh` pages — loud, not silent.

`check-backups.sh` now carries per-job staleness thresholds (`max_age_hours`, default 6);
immich uses 30, because a sync of this size can outlast the nightly check window in a way
the small tar jobs never do.

## Alerting — the trap, and how it was handled

**`check-jails.sh` false-alarms if `[immich_hosts]` is added naively.** The `alerting`
role derives its expected-jail list from every `*_hosts` inventory group and checks it
against `bastille list`. An `immich_hosts` group therefore makes it expect a Bastille
jail named `immich` that will never exist — podman's ocijail containers are not Bastille
jails, so it would page every 30 minutes.

Both halves of the fix landed with the inventory groups:

- `alerting_non_bastille_groups` (`roles/alerting/defaults/main.yaml`) removes
  `immich_hosts` and `immich_ml_hosts` from that derivation.
- `check-podman.sh` covers them instead, driven by
  `podman ps --filter status=running`. Its expected-container list is *not* derived from
  group names, because the mapping isn't one-to-one: the immich play creates two
  containers and only on `immich_active_host`, while the standby is supposed to be
  running nothing. A container that exists but is exited does **not** count as up.

Any future non-Bastille service needs the same pair, in the same commit as its group.

Still missing: a **replication dead-man's-switch** (Phase 6) — silent zrepl failure is
the real risk. Model it on `check-backups.sh.j2` (alert if the newest snapshot on asgard
is older than N hours), not on `check-zfs.sh`.

## Image pinning

**Never `:latest`.** Immich ships breaking database migrations, daemonless tracks
upstream with a lag, and the nightly `jail-pkg-upgrade.sh` does not touch podman images
— so there is no accidental-upgrade path *and* no automatic security path. Image bumps
are a deliberate, read-the-release-notes act, and the ZFS snapshot before one is the
rollback.

## Known limitations

- **Rootful podman.** Rootless is not supported on FreeBSD yet.

### The Radeon iGPU cannot help — for two different reasons

Both hosts are an **AMD Ryzen 7 5825U ("Barcelo")** with integrated Radeon graphics
(`vgapci0`, `1002:15e7`). Neither host currently loads a DRM driver and neither has
`/dev/dri`. Worth writing down why that stays true, because "just use the iGPU" is the
obvious question and the two halves have different answers.

**ML inference — genuinely impossible.** AMD GPU compute needs ROCm, and **there is no
ROCm in FreeBSD ports at all** (`rocm-runtime`: not in repo; nothing ROCm/HIP-shaped
exists). onnxruntime therefore has no AMD execution provider on this platform. CPU-only
is not a packaging gap that might close soon, it is the absence of the entire compute
stack. This is settled.

**Video transcoding — VERIFIED WORKING on the host.** Not "impossible", not "maybe".
Tested on asgard, 2026-08-07:

```
$ vainfo --display drm --device /dev/dri/renderD128
vainfo: Driver version: Mesa Gallium driver 26.1.5 for AMD Radeon Graphics
                        (radeonsi, renoir, ACO, DRM 3.54, 15.1-RELEASE)
      VAProfileH264Main    : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileH264High    : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileHEVCMain    : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileHEVCMain10  : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileVP9Profile0/2, MPEG2, VC1, JPEG : VAEntrypointVLD
      VAProfileNone        : VAEntrypointVideoProc
```

**`VAEntrypointEncSlice` for H.264 and HEVC** — encode, which is the half Immich needs.
No AV1 encode, as expected for this VCN generation.

| Piece | Package |
|---|---|
| amdgpu kernel driver | **`drm-66-kmod`** — see the trap below |
| Barcelo firmware | `gpu-firmware-amd-kmod-green-sardine` (auto-pulled) |
| `libva` 2.24.1 | `libva` |
| AMD VAAPI driver `radeonsi_drv_video.so` | **`mesa-dri`** |

> **Trap: it must be `drm-66-kmod`, not `drm-61-kmod`.** With 6.1 loaded, vainfo fails:
> ```
> amdgpu: DRM version is 3.49.0, but this driver is only compatible with
>         3.54.0 (kernel 6.6+) or later.
> MESA: error: amdgpu: ac_query_gpu_info failed.
> ```
> mesa 26.x's radeonsi needs DRM 3.54 (Linux 6.6+); `drm-61-kmod` provides 3.49. The
> `drm-kmod` metaport already depends on `drm-66-kmod` — install that rather than
> hand-picking a version, which is exactly the mistake that produced the error above.
> (`drm-latest-kmod` 6.9 also exists if 6.6 ever proves insufficient.)

`radeonsi_drv_video.so` lives in `mesa-dri` because the old `graphics/mesa-gallium-va`
port was [merged into it](https://www.freshports.org/graphics/mesa-gallium-va) on
2026-06-15 — which is why searching for a standalone VAAPI package finds nothing.

> Method note, because this bit twice: `pkg rquery "%Fn"` returns **nothing** for
> remote packages — the remote catalog carries no file lists. It reports zero files for
> every package and reads exactly like "the file isn't there". Use
> `pkg fetch -o <dir>` + `tar tf` to inspect a package you haven't installed.

So the blocker is not FreeBSD. It is that the daemonless server image bundles
`libva-intel-media-driver` and no AMD driver (see its own `io.daemonless.packages`
label) — Intel-only userspace on an AMD box. **That is a small, well-scoped upstream
request**: add `mesa-dri`, or publish an AMD image variant. See "Upstreaming" below.

Still needed locally, none of it novel:

- `kld_list="amdgpu"` on whichever host runs the server (`drm-66-kmod`).
- Pass `/dev/dri/renderD128` into the container — the same devfs-ruleset pattern as the
  ConBee II passthrough in the `zigbee2mqtt` role.
- Set Immich's transcoding acceleration to VAAPI.

Residual risk is the kmod on a headless box — the same category as the `re0` → `rge0`
NIC kmod saga, where a bad module means a physical trip. It loaded *and unloaded*
cleanly on asgard with no ill effect, but it is deliberately **not** in `rc.conf` yet.

### Proven in a container, 2026-08-07

A derived image was built on asgard and tested:

```dockerfile
FROM ghcr.io/daemonless/immich-server:3.1.0
RUN pkg install -y mesa-dri libva-utils && pkg clean -ay
```

```
$ podman run --rm --network=host --privileged --entrypoint /bin/sh \
    localhost/immich-server-amd:3.1.0 -c "vainfo --display drm --device /dev/dri/renderD128"
vainfo: Driver version: Mesa Gallium driver 26.1.5 for AMD Radeon Graphics
                        (radeonsi, renoir, ACO, DRM 3.54, 15.1-RELEASE)
      VAProfileH264Main / High : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileHEVCMain / Main10 : VAEntrypointVLD, VAEntrypointEncSlice
```

Before/after is unambiguous — the stock image ships exactly one VAAPI driver,
`iHD_drv_video.so` (Intel); the derived image adds `radeonsi_drv_video.so` (plus r600,
virtio_gpu) and VAAPI initialises.

> Build note: `podman build` needs `--network=host` here. The default build network has
> no NAT (we deliberately added no `cni-rdr` pf rules), so `pkg` inside the build fails
> with `Transient resolver failure`.

### The remaining blocker: `--privileged`

**GPU passthrough into an ocijail container currently only works with `--privileged`.**
Everything targeted was tried on asgard and does not work:

| Attempt | Result |
|---|---|
| `--device /dev/dri/renderD128` | silently ignored — no `/dev/dri` in the container |
| `--annotation org.freebsd.jail.devfs_ruleset=21` | ignored (unlike `allow.mlock` / `allow.sysvipc`, which *do* work) |
| `--mount type=devfs,dst=/dev,ruleset=21` | `Error: invalid filesystem type "devfs"` |
| `-v /dev/dri:/dev/dri` | `ocijail: create_directory: Operation not supported` |
| `--privileged` | **works** — `/dev/dri` and `/dev/drm` both present |
| a `devfsrules_jail_gpu` ruleset in `/etc/devfs.rules` | defined correctly, but nothing plumbs it into the container (removed again) |

That matters because this is the **internet-facing** Immich server. `--privileged` gives
it a wide-open devfs, which is a real security downgrade for a container reachable from
the outside — a straight trade of isolation for transcode speed. There is a certain
irony here: an ordinary Bastille jail *can* do targeted device passthrough (the
`zigbee2mqtt` role does exactly that with a devfs ruleset), and podman is the runtime
that cannot — but Immich is the one service that cannot run in a Bastille jail.

**Recommendation: stay on CPU transcoding for now.** 16 Zen 3 cores per host is
adequate, and it is not worth running the public-facing service privileged to avoid
it. Revisit if targeted passthrough lands.

### Upstreaming — two separate asks

1. **[`daemonless/immich-server`](https://github.com/daemonless/immich-server): add
   `mesa-dri`.** Small, evidence-backed, and the whole fix for AMD userspace. Attach the
   before/after `vainfo` above and offer the choice of base image (a few MB) or an
   `-amd` variant tag. The maintainer builds FreeBSD-native images for exactly this
   audience, so this should be an easy yes.
2. **podman/ocijail on FreeBSD: targeted device passthrough.** The bigger and more
   generally useful one — `--device` silently doing nothing is arguably a bug in its own
   right, and a `devfs_ruleset` annotation would fit the existing
   `org.freebsd.jail.*` annotation mechanism that already carries `allow.mlock` and
   `allow.sysvipc`. Worth filing against
   [`ocijail`](https://github.com/dfr/ocijail)/podman with the table above. This one is
   not Immich-specific and blocks every GPU workload on FreeBSD containers.

Do (1) regardless — it costs nothing and helps the next person. (2) is what would
actually make hardware transcoding usable here.

## Open questions

The four Phase 0 questions are all answered — see `spike/RESULTS.md`. What remains:

1. **Reboot survival is unverified.** Rebooting a host that serves live DNS and HTTPS
   was not done unattended. The `podman-suite` pkg-message claims `podman_enable=YES` +
   `--restart=always` restarts containers after reboot, which would remove the need for
   the custom rc.d script Phase 2 assumed. **Check at the next scheduled reboot.**
2. **The asgard capacity policy.** Its pool is 920 G *total* against mnemonic's 1.81 T.
   Cap the library, add disk, or fall back to DB-only replication — but decide before
   the library gets big, not after replication starts failing.
3. **Hardware transcoding** — see Known limitations.

### Host state left by the spike

Not yet managed by Ansible; Phase 2 must reconcile rather than assume a clean host.
`podman-suite` + `py312-podman-compose` are installed and `podman_enable=YES` is set on
**both** hosts, images are in the local stores, and `/dev/fd` is mounted at runtime but
**not** in `/etc/fstab`. Everything else the spike created was destroyed, and DNS,
ingress and CARP were verified healthy afterwards.

Additionally on **asgard**, from the GPU investigation: `drm-66-kmod` (replacing
`drm-61-kmod`), `mesa-dri` and `libva-utils` are installed, `amdgpu` is **loaded but
not in `rc.conf`** (so a reboot unloads it), and the `localhost/immich-server-amd:3.1.0`
test image is retained as evidence for the upstream report. The temporary
`devfsrules_jail_gpu` block was removed from `/etc/devfs.rules` again — it turned out to
be dead config.
