---
name: new-router-container
description: Load this skill when creating or scaffolding a new container for the MikroTik RB5009 router in this homelab repo — a router/<name>/ Containerfile, build.sh, an rb5009-<name>.rsc RouterOS script, image-watch registration, or first deployment to the router.
---

# New RB5009 container

The RB5009 runs Linux/arm64 containers from its USB disk (`usb1`). Pattern
per service: `router/<name>/Containerfile` + `build.sh` (image), a run-once
`router/rb5009-<name>.rsc` (RouterOS wiring), config on `usb1/<name>`,
and a section in `router/README.md`. Before writing anything, read
`router/README.md` ("Containers") and the closest existing container —
`router/envoy/` is the cleanest example of the current conventions.

## Image: `router/<name>/`

1. **Containerfile**:
   - `FROM --platform=linux/arm64 <base>` with a **pinned** tag. If it's
     Python-based, reuse the same base and tag as `router/p1meter`,
     `router/automations` and `router/envoy` (currently
     `python:3.14.10-alpine`) and keep them in step — one bump, all of them.
   - **No `RUN` steps**: `build.sh` stages scripts and pure-Python deps into
     `ctx/` and the Containerfile only `COPY`s. This is what lets the arm64
     image build on an x86 workstation without emulation.
   - Config, secrets and tokens are **never baked into the image** — they
     are mounted at `/config` from `usb1/<name>`. Run as a non-root user
     (`USER 65534:65534`). Set `PYTHONUNBUFFERED=1` (or equivalent) for
     logging.
2. **build.sh** — copy `router/envoy/build.sh` and adjust: stage deps into
   `ctx/`, `podman build --platform linux/arm64` with a date tag
   (`YYYYMMDD`) plus `latest`, and with `push` publish to
   `codeberg.org/readefries/<name>` (needs `podman login codeberg.org`,
   token with write:package).

## RouterOS wiring: `router/rb5009-<name>.rsc`

- Run-once, **not idempotent** (`add` lines fail on re-import). State that
  in the header, like every other `.rsc`.
- Header comment carries the full prereq list: published image tag, the
  `usb1/<name>` files to create (config from the repo, secrets by hand),
  and any device/DHCP prerequisites.
- Blocks, in the shape of `rb5009-envoy.rsc`:
  1. `/interface veth add` — own address (a free `172.16.3.x/22` + IPv6
     `...::x/64`), `gateway=172.16.3.254 gateway6=2a02:a457:f2c0::1`,
     comment `container: <name>`.
  2. `/interface bridge port add` — bridge port with `pvid=1`.
  3. `/container mounts add` — `src=usb1/<name> dst=/config`.
  4. `/container add` — `remote-image=codeberg.org/readefries/<name>:<tag>`
     (pinned), `root-dir=usb1/containers/<name>`, `mountlists=<name>`,
     `start-on-boot=yes restart-policy=always logging=yes`, a conservative
     `memory-high`, and a comment pointing at the README.
  5. Trailing note: wait for `status=stopped` in `/container print`, then
     `/container start <name>`.
- If the container **replaces a jail**, keep the jail's IP on the veth so
  clients need no changes, stop the jail with `boot off`, and comment its
  play out of `site.yaml` (rollback copy stays).

## Image-watch registration

`check-router-images.sh` (edge, daily 09:15, ntfy alert) compares pinned
tags with upstream. Add the container's **base image** (or upstream image)
to `router_container_images` in
`jails/host-config/ansible/group_vars/all/vars.yaml` — this file is the
repo's record of what's pinned — then deploy with
`--tags alerting`. Bumping a version means three places together: this var,
the Containerfile, and the running container.

## Deploy flow

1. `router/<name>/build.sh push`.
2. Create `usb1/<name>` on the router and place config + secret files
   (one line each, e.g. token / ntfy-topic). The USB disk's SMB/media
   sharing must stay off.
3. Upload the `.rsc` and `/import file=rb5009-<name>.rsc`.
4. `/container start <name>`, then verify: `/container print`, logs
   (`logging=yes` → `/log print where topics~"container"`), and reachability
   on its address.
5. Update `router/README.md`: a row in the top file table and a section
   describing the service.
