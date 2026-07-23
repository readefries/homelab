# Syncthing (FreeBSD jail)

Mirror of [`syncthing/`](../../syncthing) (the k3s deployment), running as a Bastille
jail at `172.16.3.13`. Syncthing listens on plain HTTP inside the jail — TLS
terminates once, centrally, at the [`ingress`](../ingress) front-door jail, which
reverse-proxies to this jail's GUI. Stateful and pinned to a single host (holds the
real synced data), same rationale as [`vaultwarden`](../vaultwarden) — deployed on
**midgard**.

## Components

- **Jail**: `syncthing`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages
  it directly (`syncthing`, currently 2.1.2). No build-from-source.
- **Runs as** the port's unprivileged `syncthing` user. GUI on **8384** (not proxied
  to the internet unauthenticated — see Ingress below), P2P sync on **22000** tcp/udp,
  discovery on **21027** udp — both bound directly on this jail's LAN IP (unlike the
  k3s deployment, where those ports were only reachable via a `ClusterIP` Service, so
  effectively unreachable from anywhere; the jail incidentally makes them
  LAN-reachable, which is fine — no extra pf/CARP work needed for that).
- **Config**: `/usr/local/etc/syncthing` (cert, GUI API key, device ID, database) —
  generated non-interactively once by the `syncthing` Ansible role via
  `syncthing generate` (GUI user/password from the vault), then patched to bind the
  GUI to this jail's IP instead of the default `127.0.0.1:8384`.
- **Data**: `/usr/local/syncthing-data` — `Documents` (and any other folders added via
  the GUI) plus `.filen-cli-state` (the Filen mirror's persistent sync-state dir, kept
  alongside but excluded from what actually gets synced). Folders are added under here
  via the GUI after first deploy — **not** migrated from the k3s deployment; started
  fresh by design (no paired devices/folders carried over).

## Scope decision (this migration)

The k3s deployment ran two pieces: a `syncthing` Deployment (plain Syncthing daemon)
and a separate `filen-sync` CronJob using `@filen/cli` (`filen sync`) to mirror
Syncthing's data to Filen every 15 min. That CronJob's `filen-cli` state directory was
an ephemeral `emptyDir`, wiped on every run — so every invocation was a "cold" sync
with no memory of the previous run's state, which is exactly the kind of bug that
causes genuine deletions to be silently "restored" (see incident below). It's unclear
whether that CronJob was ever actually applied to the cluster; either way it's being
retired as part of this migration, along with the Deployment itself.

This migration ports **core Syncthing** as a jail (`syncthing` daemon, for live P2P
sync with phone/laptop — Filen's own mobile app can only do photo upload, not
arbitrary two-way folder sync, hence Syncthing as the bridge), plus a **Filen mirror
running inside this same jail**, not the `backup` jail — see "Filen mirror" below.

## Filen mirror

Filen is the permanent single archive for these files (photos, music, backups,
everything) — Syncthing here only exists so phone/laptop can reach a folder in that
archive live. So the local `Documents` folder needs to stay a genuine, live,
**two-way** mirror of `filen:/Documents`, not a one-way backup.

Two approaches were tried and abandoned before landing on the current one:

1. **One-way `rclone sync`** (source-authoritative): since `Documents` is also kept
   live by real Syncthing P2P (phone), a plain one-way sync "restored" files that had
   genuinely been deleted directly on Filen (or from another device) — a one-way sync
   always forces the destination to match its (possibly stale) source, with no
   concept of "this was deleted on purpose". Caused two real incidents this session.
2. **`rclone bisync`** (in the `backup` jail, read-write mount): kept a listing from
   the prior run on each side so it could tell real deletions apart from "never
   existed here" — safer, but still fighting an architecture mismatch (Filen's rclone
   backend doesn't overwrite-by-path atomically; repeated retries during the
   incidents above had silently created duplicate same-name objects on Filen, which
   is a large part of what looked like "deleted files reappearing" — cleaned up via
   `rclone dedupe newest`).

**Current approach**: `@filen/cli`'s own `filen sync --continuous` (`syncMode:
twoWay`), running as a **persistent rc.d service inside this jail**
([`files/filen-sync`](files/filen-sync), [`files/filen-sync-wrapper.sh`](files/filen-sync-wrapper.sh),
[`files/syncPairs.json`](files/syncPairs.json)) — not a periodic cron job. Its sync
state lives at `/usr/local/syncthing-data/.filen-cli-state`, which persists across
service/jail restarts (unlike the k3s CronJob's `emptyDir`), so it always has a real
baseline to diff against and can correctly distinguish "deleted on purpose" from
"never existed" on both sides. Credentials (`filen_email`/`filen_password`) come from
the vault, rendered by the `syncthing` Ansible role into
`/usr/local/etc/filen-sync.env`. `.stfolder`/other Syncthing bookkeeping dotfiles are
excluded (`excludeDotFiles: true` in `syncPairs.json`) so they never reach Filen.

The `backup` jail's `rclone bisync` mechanism (`sync_jobs`) has been fully retired —
see [`backup/README.md`](../backup/README.md).

## Ingress

`https://syncthing.xs4some.nl` → `172.16.3.13:8384` via the `ingress` Caddy jail.
No forward-auth (not yet ported to the jails side) — auth is Syncthing's own GUI
login, plus a LAN-only IP restriction in the Caddyfile (mirrors the k8s deployment's
`ipAllowList` middleware: `172.16.0.0/22`, `2a02:a457:f2c0::/48`).

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit syncthing_hosts --tags bootstrap,syncthing,ingress
```

(`ingress` re-render picks up the Caddyfile route.)

## Known upstream bug: FreeBSD paths always rejected by `@filen/cli` sync

`@filen/cli` bundles `@filen/sync` directly into `build/index.js` (not loaded from
`node_modules/@filen/sync/dist` at runtime — patching that copy alone does nothing).
Its `isValidPath()` path-validation gate is a `switch (process.platform)` with
explicit `win32`/`darwin`/`linux` cases and a hard `default: return false` for
anything else. Node reports FreeBSD as `process.platform === "freebsd"`, which isn't
one of those cases, so **every single path fell into that default and was silently
rejected as `invalidPath`** — 100% of files on both sides, every cycle, with no error
and a misleadingly happy `Done syncing` log line. This is what made `Documents` look
"unsynced" after the jail was rebuilt: local truly was empty, but nothing was ever
re-pulled from Filen to fill it back in (plain `filen download`/`upload` worked fine
throughout — this is specific to the `sync` engine's tree-diffing).

Root-caused against `FilenCloudDienste/filen-sync`'s source (`src/utils.ts`) —
upstream has no FreeBSD handling anywhere, and
[`filen-cli#425`](https://github.com/FilenCloudDienste/filen-cli/issues/425) is a
still-open, unaddressed generic "FreeBSD support" request with no detail on this
specific bug. Worked around locally by patching the installed `build/index.js` to
alias the `linux` case for `freebsd` too (same POSIX rule set — only NUL and `/` are
actually illegal in a filename on UFS/ZFS) — see the `Bastillefile` for the exact
`sed` patch and full rationale. This is a source patch against an unpinned `latest`
npm install, not an upstream fix — re-verify after any `@filen/cli` upgrade, and
ideally get the fix merged upstream so this workaround can be dropped.

## Status

Jail deployed and running on midgard (2026-07-21) at `172.16.3.13`, GUI reachable at
`https://syncthing.xs4some.nl` (LAN-only + GUI login). `Documents` restored from the
existing Filen copy (297 MiB / 277 files) after the one-way-sync incidents above;
Filen-side duplicate objects from those incidents cleaned up via `rclone dedupe`.
Filen mirroring now runs as a persistent `@filen/cli` service inside this jail (see
above) rather than a cron job in the `backup` jail, patched to work around the
FreeBSD `isValidPath` bug above. The old k3s `syncthing` Deployment/CronJob
manifests, Ansible role, and container-rebuild workflow have been removed from the
repo (2026-07-22). `Documents` re-verified restored (250 MiB / 277 items) after the
`isValidPath` fix (2026-07-22); a stray `.stfolder` that leaked to Filen during
manual debugging (bypassing `excludeDotFiles` via the CLI's literal-pair syntax) was
cleaned up — the real service, driven by `syncPairs.json`'s `excludeDotFiles: true`,
does not re-upload it. Next: configure Syncthing device pairing (phone, laptop) via
the GUI, and try to get the `isValidPath` FreeBSD fix merged upstream.
