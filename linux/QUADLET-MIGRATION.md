# Plan: Compose → Podman Quadlet, one systemd unit per container

Status: proposed (2026-12-20). Target: `edge_linux` (Debian 13, Podman 5.4, rootless).

## Why

The whole stack is one oneshot user unit, `homelab-linux.service`, that runs
`preflight.sh` and then `compose up -d --build`. Any failure stops all services.

Confirmed failure on the 2026-12-20 boot: `preflight.sh` failed
`less than 10 GiB is available for staged restores` (Immich v4 WIP had filled the
disk), so nothing started. Other latent boot hazards:

- `After=network-online.target` has no effect in a user unit; UniFi binds
  `172.16.31.1` (wg0) and races `wg-quick@wg0`.
- `--build` at boot needs registries and network.
- The 600 s start timeout covers the sequential health waits of 17 containers.
- Rootless `restart: unless-stopped` is not applied after a reboot without
  `podman-restart.service`.

## Target design

### Workloads

| Workload target | Containers | Starts after |
|---|---|---|
| `edge.target` | caddy (host net) | nothing; Caddy serves its per-route 502s |
| `mail.target` | mail (host net) | — |
| `vault.target` | vaultwarden | — |
| `identity.target` | pocket-id | — |
| `calendar.target` | radicale, vdirsyncer | vdirsyncer: radicale healthy |
| `unifi.target` | unifi-db, unifi | unifi: unifi-db healthy and wg0 address present |
| `metrics.target` | victoria-metrics, grafana, telegraf | grafana and telegraf: victoria-metrics healthy |
| `sync.target` | syncthing, filen-sync | filen-sync: syncthing healthy |
| `immich.target` | immich-postgres, immich-redis, immich-server | immich-server: both healthy. All on `/srv/data2` (enabled 2026-12-21, v4.0.1) |

`homelab.target` (`WantedBy=default.target`) wants every enabled workload target.
Workloads have no dependencies on one another. Caddy reaches backends through
`127.0.0.1` published ports, so no cross-workload network is needed.

### File layout

- Source: Jinja templates in `roles/linux-edge/templates/quadlet/`, rendered by
  Ansible with absolute paths and image tags (Quadlet does not interpolate `${VAR}`).
- Rendered Quadlet files: `~/.config/containers/systemd/` — `*.container`,
  `<workload>.network`, `caddy-data.volume`, `caddy-config.volume`.
- Rendered plain units: `~/.config/systemd/user/` — `homelab.target`,
  `<workload>.target`.

### Compose → Quadlet mapping

| Compose | Quadlet |
|---|---|
| `container_name` | `ContainerName=` (**keep the current names**: backup, smoke, verify scripts and fail2ban use them) |
| `security_opt: no-new-privileges` | `NoNewPrivileges=true` |
| `security_opt: seccomp=…` | `SeccompProfile=` |
| `cap_drop: ALL` / `cap_add` | `DropCapability=ALL` / `AddCapability=` |
| `read_only`, `tmpfs` | `ReadOnly=true`, `Tmpfs=` |
| `mem_limit`, `cpus` | `PodmanArgs=--memory=… --cpus=…` |
| `ports` | `PublishPort=` |
| `network_mode: host` | `Network=host` |
| default project network | `Network=<workload>.network` |
| `healthcheck` | `HealthCmd=`, `HealthInterval=`, `HealthTimeout=`, `HealthRetries=`, plus `Notify=healthy` and `HealthOnFailure=kill` |
| `depends_on: service_healthy` | `Requires=` + `After=` on the dependency's `.service` (it reaches *active* only when healthy because of `Notify=healthy`) |
| `restart: unless-stopped` | `[Service] Restart=on-failure`, `RestartSec=10s` |
| `environment` from `.env.secrets` | `Secret=<name>,type=env,target=VAR` via Podman secrets (Ansible `containers.podman.podman_secret`); non-secret values as `Environment=` |
| named volumes | `.volume` with `VolumeName=homelab-linux-spike_caddy-data` (and `_caddy-config`) to **reuse the existing data** |
| `build:` (mail, vdirsyncer, syncthing, filen-sync) | Ansible builds and tags `localhost/homelab-<svc>:<git-sha>` at deploy time; the `.container` references that tag. No builds at boot |

Each `.container` gets `[Unit] PartOf=<workload>.target` and
`[Install] WantedBy=<workload>.target`, so `systemctl --user restart metrics.target`
restarts the whole workload. `TimeoutStartSec=` is set per container from its
health budget (Immich ~5 min, the rest 1–2 min).

### UniFi and wg0

A user unit cannot order itself after the system unit `wg-quick@wg0`. `unifi.container`
gets a bounded wait:

```ini
ExecStartPre=/bin/sh -c 'for i in $(seq 120); do ip -4 -o addr show | grep -q " 172.16.31.1/" && exit 0; sleep 1; done; exit 1'
```

Alternative: set the `net.ipv4.ip_nonlocal_bind=1` sysctl so the bind succeeds before
wg0 is up. It is implicit and affects the whole host, so the explicit wait is preferred.

### Preflight

`preflight.sh` no longer runs at boot (done in phase 0). Its secret and tool checks
become an Ansible deploy step. The 10 GiB free-space check already runs in
`restore-download.sh` and `restore-apply.sh`, the only places that stage restores.

### Auto-updates: minor versions only

`AutoUpdate=registry` plus the user `podman-auto-update.timer`. Podman follows a
**tag**, so the tag defines what counts as minor. Each image tracks a moving tag
that cannot cross a major version. Because of `Notify=healthy`, if an updated
container does not become healthy, `podman auto-update` rolls it back to the
previous image.

| Image | Was | Now (`linux_images` in the role defaults) | AutoUpdate |
|---|---|---|---|
| caddy | `2.10-alpine` | `2-alpine` | registry: all 2.x |
| pocket-id | `v2.19.3` | `v2` | registry: all 2.x (**v3 is out**: a manual upgrade) |
| mongo (UniFi) | `8.0.38` | `8.0` | registry: 8.0 patches (UniFi supports specific minors; FCV bumps are manual) |
| unifi (linuxserver) | `10.6.109-ls158` | `10.6.109` | registry: linuxserver rebuilds |
| grafana | `latest` (13.3.2) | `13.3` | registry: 13.3 patches; no major tag is published |
| telegraf | `latest` (1.40.4) | `1.40` | registry: 1.40 patches; no major tag is published |
| vaultwarden | `1.37.5-alpine` | same | none: only exact versions published |
| victoria-metrics | `latest` (v1.158.0) | `v1.158.0` | none: only exact versions published |
| radicale | `latest` (3.9.3) | `3.9.3.1` | none: only exact versions published |
| immich-server / immich-postgres | `v4.0.1` / `19-vectorchord1.5.0` | pinned, manual upgrades (DB migrations) | — |

Verified 2026-12-20 with `podman search --list-tags` on the host.

Re-checked 2026-12-21: vaultwarden, victoria-metrics and unifi still publish only
exact versions (plus `latest`/`alpine`, which cross majors); grafana and telegraf
publish minor tags (`13.4`, `1.41`) but no major tag. Radicale now has `3` and `3.9`
tags, but they point at a rolling build that matches no release tag, so radicale stays
on exact releases.

#### How updates run (done 2026-12-21)

Everything goes through `linux/scripts/image-update.py`, which takes one lock (so
the two jobs never restart containers at the same time) and reports to ntfy.

- **Moving tags: `podman-auto-update.timer`** (Podman's own user timer, daily around
  midnight), enabled by the role. A drop-in
  (`~/.config/systemd/user/podman-auto-update.service.d/homelab.conf`) runs
  `image-update.py auto-update` instead of the plain `podman auto-update`. Same
  update and rollback, plus a report of every container it updated, rolled back or
  failed on.
- **Minor bumps within the major: `homelab-image-track.timer`** (weekly, Sunday
  05:00). Applies to vaultwarden, victoria-metrics, radicale, grafana, telegraf and
  unifi: `linux_image_track` in the role defaults holds one regex per container, and
  the regex fixes the major (`^1\.(\d+)\.(\d+)-alpine$`, `^13\.(\d+)$`, …).
  `image-update.py track` lists the registry tags, takes the highest that matches and
  sorts above what runs, pulls it, and writes the Quadlet drop-in
  `~/.config/containers/systemd/<container>.container.d/90-image-track.conf`
  (`Image=<repo>:<new tag>`). Then it reloads systemd and restarts the unit.
  `Notify=healthy` makes the restart wait for a healthy container. If the new
  container does not become healthy, the tracker restores the previous drop-in,
  restarts again, and records the tag as failed (it is skipped until a newer one
  appears). Either way, it then starts `homelab.target`, because a failed start stops
  the units that `Requires=` it (grafana and telegraf on victoria-metrics, vdirsyncer
  on radicale), and restarting the dependency does not bring them back.
- mongo is not tracked: it stays on `8.0` patches.

**The repo pin is the floor; the host may run ahead of it, visibly.** A deploy never
reverts a tracker bump: the drop-in overrides the rendered unit. On every deploy,
`image-update.py reconcile`:

- removes drop-ins that the repo pin has caught up with or passed, or whose image or
  pattern no longer matches (a major upgrade), and restarts those containers;
- fails the deploy if a pin doesn't match its own pattern;
- prints every container the host runs ahead of the repo as a deploy warning
  ("Bump linux_images in roles/linux-edge/defaults/main.yaml").

The weekly tracker report repeats the same drift list until the repo is updated.

**Bumping the repo pins:** run `python3 ~/homelab/linux/scripts/image-update.py status`
on the host (or read the ntfy report), copy the running tag into `linux_images` in
`roles/linux-edge/defaults/main.yaml`, commit and deploy. The deploy removes the
now-redundant drop-in, and the container restarts on the same image. For a **major**
upgrade, change the pin and the pattern together; the tracker never does that.

Other commands: `image-update.py track --dry-run` lists candidates without changing
anything; `IMAGE_TRACK_CONFIG=<file>` points the script at another configuration.

**ntfy goes over IPv4.** ntfy.sh rate-limits anonymous publishers per IPv6 /64, and
the VPS shares its /64 with other OVH customers: over IPv6 every publish got
`429 daily message quota reached`, while IPv4 worked. The script uses `curl -4`.
Grafana's ntfy contact point, on the same host, is probably affected the same way.

**Verified 2026-12-21:** a forced bad update (victoria-metrics `-scratch` image, which
has no shell for the health check) was rolled back automatically. The drop-in was
removed and v1.158.0 came back healthy. That test exposed the `Requires=` gap, now
covered by the `homelab.target` start. The first real run then moved vaultwarden
1.37.5 → 1.38.0, victoria-metrics v1.158.0 → v1.159.0, grafana 13.3 → 13.4 and
telegraf 1.40 → 1.41, all healthy. The pins were bumped in the repo, and the next
deploy removed the four drop-ins (the table above shows the tags before that run).

Locally built images use `AutoUpdate=local`. Their base images are refreshed at deploy time.

## Migration phases

Throughout the migration, `compose.yaml` keeps running services that are not migrated
yet. Each migrated service moves into the Compose profile `migrated`. `compose up`
ignores profiled services, so the old unit and Quadlet never manage the same container.

### Phase 0: stopgap (repo changes done 2026-12-20; deploy pending)

1. ✅ Removed `ExecStartPre=preflight.sh` from `homelab-linux.service.in`. The 10 GiB
   check now also runs in `restore-download.sh` and `restore-apply.sh`;
   `preflight.sh` stays available as a manual check.
2. ✅ `profiles: [immich]` on `immich-postgres`, `redis` and `immich-server`, so
   `up -d` skips them. `restore-apply.sh` passes `--profile immich` when restoring
   Immich; the README bring-up command does the same.
3. ☐ Deploy, then `podman rm` the stopped Immich containers.
4. ☐ Reboot and confirm everything except Immich starts without manual steps.

### Phase 1: scaffolding (nothing enabled) — done 2026-12-20

Built: `roles/linux-edge/tasks/quadlet.yaml`, `templates/quadlet/` (units, targets,
`env/` secret files) and the Quadlet variables in `defaults/main.yaml`. Deployed and
validated on the host (`quadlet -dryrun`, `systemd-analyze --user verify`); no unit
is loaded until its workload is in `linux_quadlet_enabled_workloads`.
`image-track` and the `podman inspect` comparison script were added later (2026-12-21 and 2026-12-20).

Original checklist:

- Templates, targets, Podman secrets and image build/tag tasks in the role.
- Validation in the role and CI:
  `/usr/libexec/podman/quadlet -dryrun -user` and `systemd-analyze --user verify`.
- Check the tracking tags in the table above, then write `image-track` for the fallback images.
- A comparison script: `podman inspect` on old vs new containers (caps, seccomp,
  read-only, mounts, limits, ports) so hardening cannot regress.

### Phase 2+: one workload at a time

Progress:

- ✅ **metrics** (2026-12-20). Hardening identical apart from the expected changes:
  network `homelab-metrics`, VictoriaMetrics auth key via `-envflag.enable`
  (delete without the key still returns 401), and no extra `/bin/sh -c` around
  health checks. Data intact, Telegraf writing, Grafana reaches VictoriaMetrics by
  name, and a killed container is restarted by systemd. Grafana moved
  13.3.2 → 13.3.3 through the `13.3` tag.
- ✅ **calendar** (2026-12-20). Hardening identical apart from the network and a
  new `TZ` for Radicale (Compose's per-service `environment:` had replaced the
  shared one). Radicale answers directly and through Caddy, vdirsyncer reaches it
  by name and completes syncs, and 12,687 items are intact.
- ✅ **identity + vault** (2026-12-20). Hardening identical apart from the networks.
  Both sites answer through Caddy, the Pocket-ID OIDC issuer is unchanged, the
  Vaultwarden admin token is loaded, and its 4 users are intact.
- ✅ **sync** (2026-12-20). Hardening identical apart from the network. Syncthing is
  healthy with its device connected; filen-sync now runs only the Documents pair.
  Found while migrating, not caused by it: both Syncthing folders (`docs`,
  `music`) have relative paths that don't exist in the container ("folder path
  missing"), so the Filen → edge → Syncthing → phones chain has been broken since
  the Linux move. Fix separately: point `docs` at `/data/Documents`.
- ✅ **unifi** (2026-12-20). Hardening identical apart from the network and a new
  `TZ` for MongoDB. Controller 10.6.109 up with both sites; inform/STUN ports bound
  on the WireGuard address after the ExecStartPre wait; all three access points back
  in contact within about two minutes. Both containers healthy about 1 minute after
  the start.
- ✅ **edge** (Caddy, 2026-12-20). Hardening identical; all 10 sites return the same
  status and the same certificates (volume reuse worked, nothing re-issued).
  Outage of about 3.5 minutes instead of seconds: a `sed` that appended to the
  enabled list also matched the `- unifi` entry in `linux_quadlet_env_files`, so
  the first deploy failed after Caddy was already removed. Edit lists in the
  defaults by section, not by a bare `- name` pattern.
- ✅ **mail** (2026-12-20). Hardening identical. Same ports and certificate, STARTTLS
  works, queue empty, no errors; the journal identifier stays `mail`, so the
  fail2ban mirror keeps working. Switched without removing the Compose container
  first: the unit's `--replace` took it over, so a failed deploy would have left the
  old one running.

Mail logging (fixed 2026-12-21): `postfix start-fg` (not PID 1) runs `master -s`,
which keeps only stdout open, so `maillog_file = /dev/stderr` sent every Postfix line
to /dev/null. Now `maillog_file = /dev/stdout`, and submission logs as
`postfix/submission/smtpd`. The health check checks the master PID instead of running
`postfix status`, which logs a line on every run. The fail2ban mirror writes
`journalctl -o short-iso` and the filter anchors its `datepattern` to that UTC
timestamp, because the daemons log in Europe/Amsterdam on a UTC host and fail2ban's
`logtimezone` only takes fixed offsets (a named zone crashes fail2ban at start, though
`fail2ban-client -t` passes; the role now checks that the jail runs). The filter now
matches Dovecot 2.3's `Disconnected: … (auth failed, N attempts …)` lines.

Mail size limit (2026-12-21): 100 MiB (`message_size_limit = 104857600`) in the
runtime main.cf and the image's default main.cf; `mailbox_size_limit` and
`virtual_mailbox_limit` are 0 (delivery is LMTP, so they would only undercut it).
Nothing else on the path caps size: Dovecot has no quota plugin, rspamd 3.4 has no
`max_message` (a 95 MB scan peaked the container at ~420 MB of its 1 GiB), and getmail
has no `max_message_size`. Outgoing mail is still capped by the Soverin relay, which
advertises `SIZE 52428800` (50 MiB).

dns.xs4some.nl (2026-12-21): AdGuard rewrites it to the edge VIP and public DNS
CNAMEs it to edge, but the Linux Caddyfile had no site for it. Caddy had no
certificate for that SNI and answered with a TLS `internal_error` alert. The site now
exists (LAN-only, proxied to AdGuard at 172.16.3.7:3000 over wg0). Caddy mounts the
`linux/caddy/` directory rather than the file (rsync replaces the file, which a
single-file bind mount never sees), and the role runs `caddy reload` on every
deploy. Still pending on the router: DoH answers REFUSED until AdGuard's
`dns.trusted_proxies` includes `172.16.31.1/32` (it still lists the retired
mnemonic ingress `172.16.3.11/32`).

Gotcha: compose links dependent containers, so remove dependents first
(`podman rm telegraf grafana` before `victoria-metrics`). Quadlet's `--replace`
also covers leftovers.

Compare hardening with `scripts/inspect-hardening.sh <containers>` before and after.

Gotcha: Quadlet drops a trailing `"` from `HealthCmd=`. vdirsyncer's
`test -n "$(…)"` became a shell syntax error, so it was always unhealthy. Write
health checks so they don't end in a double quote; check the stored command with
`podman inspect <c> --format '{{json .Config.Healthcheck.Test}}'`.

Order, from lowest to highest risk: **metrics → calendar → identity → vault → sync →
unifi → edge (caddy) → mail**.

Per workload:

1. Render units; `systemctl --user daemon-reload`.
2. `compose.sh stop <svcs> && compose.sh rm -f <svcs>`; add the services to profile `migrated`.
3. `systemctl --user enable --now <workload>.target`.
4. Run the inspect comparison, `smoke-test.sh` and the service's checks in
   `verify-restore.sh`.
5. Rollback: `systemctl --user disable --now <workload>.target`, remove the profile,
   then `compose.sh up -d <svcs>`.

Extra checks for mail: the fail2ban journal mirror (`homelab-mail-journal.service`)
still matches, and `smoke-mail.sh` passes. Do mail in a quiet window.

### Final cut-over — done 2026-12-20

- `homelab-linux.service` and the Compose validate/reconcile tasks are gone from
  the role; the role disables and removes the old unit.
- The backup unit runs `After=homelab.target`.
- `restore-apply.sh` stops units and starts their workload targets; Immich still
  goes through the Compose `immich` profile.
- `compose.yaml` keeps only the parked Immich lab; `compose.sh` stays for that and
  the `hardening/` labs. `preflight.sh` validates the Quadlet units instead.
- README and CLAUDE.md describe the Quadlet workflow.

Original checklist:

- Reboot and confirm every enabled workload comes up; `systemctl --user list-dependencies homelab.target`.
- Remove `homelab-linux.service` and the Compose reconcile tasks from the role.
- Backup unit: `After=homelab.target`.
- `restore-apply.sh`: replace `compose.sh stop/up` with `systemctl --user stop/start <svc>.service`.
- Retire `compose.yaml`, `compose.sh` and `validate-compose.sh`; update `README.md`
  and `CLAUDE.md` deploy instructions.

### Later

Immich, once its data is on the second disk: `immich.target`, data volume on the
second disk, a `RequiresMountsFor=` on the mount, and its own disk-usage alert in Grafana.
