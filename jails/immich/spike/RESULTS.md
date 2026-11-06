# Phase 0 spike — VERDICT: PASS

Run 2026-08-07 on mnemonic + asgard. The full stack was stood up, exercised end to end,
and torn down. **All four gating questions are answered, and the answer to Q3 removed
the largest risk from the design rather than confirming it.**

Headline: Immich **v3.1.0** ran natively on FreeBSD 15.1, served the web UI and API,
ingested a photo, generated thumbnail + preview via vips, and produced a 512-dimension
CLIP embedding stored in VectorChord — with the ML inference running **on asgard** and
the server on mnemonic.

---

## Preflight

Both hosts: `ok=8 warn=4 fail=0`. The warnings were only "podman not installed /
fdescfs not mounted / pf not configured", i.e. the work itself.

| | mnemonic | asgard |
|---|---|---|
| release | 15.1-RELEASE-p1 | 15.1-RELEASE |
| CPU | 16 cores, **AVX** | 16 cores, **AVX** |
| RAM | 14 G free / 28 G | 25 G free / 31 G |
| zroot | 1.81 T (1.77 T free) | 920 G (914 G free) |
| `.17` addresses | free | free |

AVX on both → the **default `immich-ml` tag**, not `no-avx`.

The RAM split confirms ML-on-asgard. The **capacity trap is confirmed and is worse than
assumed**: asgard's pool is 920 G *total*, so the library can only grow to roughly that
before replication becomes impossible. Decide that policy early.

### Packages (verified, `latest` branch)

| Package | Version | Note |
|---|---|---|
| `podman` | 5.8.4 | |
| `ocijail` | **0.6.0** | ≥ 0.5.0 required for postgres — satisfied |
| `podman-suite` | 20260414 | buildah, catatonit, podman, skopeo |
| `py312-podman-compose` | 1.5.0 | **not** `podman-compose` — that name does not exist |
| `redis` / `valkey` | 8.8.1 / 9.1.1 | native fallback |

---

## Q1 — Does immich-server bind an address the ingress jail can reach? **YES**

This was the design-killer candidate. It is not a problem on this image.

```
$ sudo sockstat -l | grep 2283
1000  node  75966  37  tcp46  *:2283  *:*
```

Binds `*:2283` (tcp46), not `127.0.0.1`. Verified reachable over the floating alias
from **both** ingress jails:

```
mnemonic ingress -> http://172.16.3.17:2283/api/server/ping   {"res":"pong"}
mnemonic ingress -> .../api/server/version   {"major":3,"minor":1,"patch":0}
asgard  ingress -> http://172.16.3.17:2283/api/server/ping   {"res":"pong"}   # cross-host
```

The cross-host result matters: asgard's Caddy can reverse-proxy mnemonic's stack, which
is what the shared `Caddyfile.j2` requires.

> Gotcha for later scripts: FreeBSD `fetch` has no `--connect-timeout`; use `-T`.

## Q2 — Container-to-container DNS? **MOOT — not needed**

Host networking was chosen instead (see Q3), so the containers address each other as
`127.0.0.1`. `DB_HOSTNAME=127.0.0.1` and `REDIS_HOSTNAME=127.0.0.1` worked immediately.
Podman's bridge networking and its name resolution were never exercised and are not
part of the design.

## Q3 — Does podman's pf integration coexist with ours? **NOT NEEDED — and it would have broken pf**

**The design uses `--network=host` and therefore needs no pf changes at all.** No
`cni-rdr` anchors, no outbound NAT rule, no `net.pf.filter_local=1`. The whole stack was
run and verified with `/etc/pf.conf` untouched and `net.pf.filter_local=0`.

That is worth taking, because the pf route is a genuine trap. Tested with `pfctl -n`
(parse-only, never loaded):

- **Appending the podman block at EOF — the `blockinfile` default — is REJECTED:**
  ```
  /tmp/pf-append.conf:25: Rules must be in order: options, ethernet, normalization,
                          queueing, translation, filtering
  ```
  Our `pf.conf` has **three** managed blocks, and the last one
  (`ANSIBLE MANAGED AUTHDNS TRANSFER`) ends in *filter* rules (`block in quick` /
  `pass in quick` for the AXFR rate-limiting). Translation rules cannot follow them, so
  an appended podman block makes `pfctl -f` fail outright — on hosts serving live DNS
  and HTTPS.
- **Inserting before the AUTHDNS block parses fine.** If published ports are ever
  needed, the podman block must use `insertbefore: '# BEGIN ANSIBLE MANAGED AUTHDNS
  TRANSFER'`, the same anchoring trick the `alerting` role already uses for
  `syslog.conf`.

Keep this recorded even though the design avoids it — it is exactly the kind of thing
that gets rediscovered painfully.

## Q4 — Does the stack run on 15.1? **YES**

- **VectorChord is real and works.** This was the dependency with no FreeBSD port:
  ```
  vchord   0.5.3    vchord: Vector database plugin for Postgres, written in Rust
  vector   0.8.2    vector data type and ivfflat and hnsw access methods
  pg_trgm  1.6
  ```
  Both satisfy Immich's accepted ranges (pgvector ≥0.7 <0.9; VectorChord ≥0.3 <2.0). The
  server started without complaint, so its startup version check passed.
- **Postgres 18.4** initialised cleanly on a `recordsize=16K` dataset with
  `allow.sysvipc`.
- **Server v3.1.0** started, feature flags show `smartSearch`, `facialRecognition`,
  `ocr`, `duplicateDetection` all true.
- **Upload works.** A photo POSTed to `/api/assets` produced, on the library dataset:
  ```
  upload/<user>/de/f1/def18565-....jpg
  thumbs/<user>/fa/91/fa918635-..._thumbnail.webp
  thumbs/<user>/fa/91/fa918635-..._preview.jpeg
  ```
  So the vips path, the `/data` mount and the DB writes all work.
- **Cross-host ML works.** With `machineLearning.urls` set to
  `http://172.16.2.17:3003`, asgard downloaded the CLIP models (580 M cache) and served
  inference:
  ```
  select vector_dims(embedding), pg_typeof(embedding) from smart_search;
   512 | vector
  ```
  onnxruntime logs a benign `Unknown CPU vendor` warning and works regardless.

**Not verified: reboot survival.** That needs rebooting a host currently serving live
DNS and HTTPS, so it was not done unattended. The `podman-suite` pkg-message claims
`podman_enable=YES` + `--restart=always` *does* restart containers after reboot, which
would remove the need for the custom rc.d script Phase 2 assumed. **Verify at the next
scheduled reboot before relying on it.**

---

## Decisions this spike settles

| Decision | Outcome |
|---|---|
| networking | **`--network=host`.** No pf changes, no NAT, no port publishing. |
| service addressing | `DB_HOSTNAME` / `REDIS_HOSTNAME` = `127.0.0.1` |
| reachability | rge0 alias `172.16.3.17`, floating with the active host — verified from both ingress jails |
| postgres image | `ghcr.io/daemonless/immich-postgres:18` (18.4, vchord 0.5.3) |
| server / ML image | `ghcr.io/daemonless/immich-{server,ml}:3.1.0`, default (AVX) ML variant |
| redis | see below |
| required annotations | postgres: `allow.sysvipc=true` + `sysvmsg/sysvsem/sysvshm=new`; server & ML: `allow.mlock=true` |
| pf | **untouched** — but if published ports are ever needed, `insertbefore` the AUTHDNS block |

### Verified-good container invocations (input to Phase 3)

```sh
# postgres
podman run -d --name immich-postgres --network=host \
  --annotation org.freebsd.jail.allow.sysvipc=true \
  --annotation org.freebsd.jail.sysvmsg=new \
  --annotation org.freebsd.jail.sysvsem=new \
  --annotation org.freebsd.jail.sysvshm=new \
  -e POSTGRES_PASSWORD=... -e POSTGRES_DB=immich \
  -v /zroot/immich/pgdata:/var/lib/postgresql/data \
  ghcr.io/daemonless/immich-postgres:18

# server
podman run -d --name immich-server --network=host \
  --annotation org.freebsd.jail.allow.mlock=true \
  -e DB_HOSTNAME=127.0.0.1 -e DB_USERNAME=postgres -e DB_PASSWORD=... \
  -e DB_DATABASE_NAME=immich -e REDIS_HOSTNAME=127.0.0.1 -e TZ=Europe/Amsterdam \
  -v /zroot/immich/config:/config -v /zroot/immich/library:/data \
  ghcr.io/daemonless/immich-server:3.1.0

# ML (asgard)
podman run -d --name immich-ml --network=host \
  --annotation org.freebsd.jail.allow.mlock=true \
  -v /zroot/immich-cache:/cache \
  ghcr.io/daemonless/immich-ml:3.1.0
```

### Redis — resolved

`ghcr.io/daemonless/redis` exists and is tagged `*-pkg-latest`: it is literally the
FreeBSD redis package in a container. Ports has `redis-8.8.1` natively, so it is the
same software either way. The container was used in the spike and worked.

**Recommendation: run redis as an ordinary Bastille jail instead.** It drops the podman
container count from three to two on mnemonic, keeps a piece of the stack in the
well-understood runtime, and costs a three-line Bastillefile identical to every other
jail here. Redis holds only the job queue (ephemeral), so it needs no failover
coordination.

### Security items to carry into Phase 3 (do not skip)

- **Postgres listens on `*:5432` under host networking** (`listen_addresses = '*'`),
  so it is exposed on every host address including the LAN. It **must** be pinned to
  `127.0.0.1` via `postgresql.conf` in the config volume. Same for redis on 6379.
- **`immich-ml` on asgard listens on `0.0.0.0:3003`** and has no authentication. It
  must be reachable from mnemonic but from nothing else — needs a pf rule or a bind
  address, not left open on the LAN.
- The spike's throwaway postgres password must not survive into the real deploy; use
  the vault.

---

## Corrections to the plan this spike forced

1. **daemonless is not lagging upstream.** It publishes up to 3.1.0 plus release
   candidates, and the images carry sigstore attestations. The README's "tracks upstream
   with a lag" claim was wrong and has been fixed.
2. **The pf integration risk is gone**, because host networking sidesteps it. Phase 2
   shrinks accordingly.
3. **"No hardware transcoding on FreeBSD" was wrong.** Both hosts are AMD Ryzen 7
   5825U (Barcelo) with a Radeon iGPU, and every FreeBSD piece exists: `drm-61-kmod`,
   `gpu-firmware-amd-kmod-green-sardine`, `libva` 2.24.1, and — verified via
   `pkg fetch` + `tar tf` — `radeonsi_drv_video.so` inside `mesa-dri-26.1.5_1`. The old
   `graphics/mesa-gallium-va` port was merged into `mesa-dri` on 2026-06-15, which is
   why searching for a separate VAAPI package finds nothing. The actual gap is that the
   daemonless image bundles Intel-only VAAPI userspace — see the README's "Upstreaming"
   section. **GPU ML remains genuinely impossible**: no ROCm in ports at all.

   Method warning: `pkg rquery "%Fn"` returns nothing for *remote* packages (the remote
   catalog has no file lists) and reads exactly like "file absent". Use
   `pkg fetch -o <dir>` + `tar tf` to inspect an uninstalled package.

## State left on the hosts

The spike cleaned up after itself: containers removed, `zroot/immich-spike` and
`zroot/immich-cache-spike` destroyed, both `.17` aliases removed, `/etc/pf.conf`
untouched, `net.pf.filter_local` still `0`. Verified afterwards that DNS (both VIPs),
all three tested HTTPS hostnames, and CARP MASTER/BACKUP state are healthy.

**Left in place deliberately, and not yet managed by Ansible** — Phase 2 must reconcile
these rather than assume a clean host:

- `podman-suite` + `py312-podman-compose` installed on **both** hosts
- `podman_enable=YES` in `rc.conf` on **both** hosts
- `/dev/fd` mounted (runtime only — **not** in `/etc/fstab`, so it will not survive a
  reboot)
- pulled images in podman's local store on both hosts
