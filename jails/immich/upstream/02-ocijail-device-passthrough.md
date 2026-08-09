# Issue draft → https://github.com/dfr/ocijail/issues

**Title:** No way to expose a device (e.g. `/dev/dri`) to a container short of `--privileged`

---

### Summary

There appears to be no targeted mechanism to make a host device visible inside an
ocijail container. `--privileged` works, but it exposes the whole devfs, which is a poor
trade for a network-facing workload that needs exactly one render node.

Concretely: GPU-accelerated video transcoding on FreeBSD requires
`/dev/dri/renderD128` inside the container. Everything except `--privileged` fails.

An ordinary `jail(8)` handles this well with `devfs_ruleset`, so the capability exists
one layer down — it just doesn't seem reachable from the OCI side.

### Environment

- FreeBSD 15.1-RELEASE, amd64
- podman 5.8.4, ocijail 0.6.0 (both from ports, `latest` branch)
- AMD Ryzen 7 5825U, `drm-66-kmod` loaded, host has `/dev/dri/{card0,renderD128}`

### What I tried

| Attempt | Result |
|---|---|
| `--device /dev/dri/renderD128` | **silently ignored** — container starts, no `/dev/dri` |
| `--annotation org.freebsd.jail.devfs_ruleset=21` | ignored; the jail is created with `devfs_ruleset=0` regardless (see below) |
| `--mount type=devfs,dst=/dev,ruleset=21` | podman: `Error: invalid filesystem type "devfs"` |
| `-v /dev/dri:/dev/dri` | `ocijail: filesystem error: in create_directory: Operation not supported [".../dev/dri"]` |
| ruleset defined in `/etc/devfs.rules` and applied | ruleset is valid (`devfs rule -s 21 show` lists it), but nothing plumbs it into the container |
| `--privileged` | **works** — `/dev/dri` and `/dev/drm` both present |

The `devfs_ruleset` annotation is demonstrably not reaching the jail:

```console
$ sudo podman run -d --name dfstest --entrypoint /bin/sh \
    --annotation org.freebsd.jail.devfs_ruleset=21 <image> -c "sleep 45"
$ jls -j <jid> -h devfs_ruleset
0        # asked for 21
```

For contrast, sibling annotations in the same namespace **are** applied — this is what
makes `devfs_ruleset` look like an omission rather than a design decision:

```console
$ sudo podman run -d --entrypoint /bin/sh \
    --annotation org.freebsd.jail.allow.mlock=true <image> -c "sleep 60"
$ jls -j <jid> -h allow.mlock
true     # honoured
```

`org.freebsd.jail.allow.sysvipc` likewise works — it is what makes the PostgreSQL
image in this stack start at all.

Reproduce:

```console
$ sudo kldload amdgpu && ls /dev/dri
card0  renderD128

$ sudo podman run --rm --entrypoint /bin/sh \
    --device /dev/dri/renderD128 <any-freebsd-image> -c "ls /dev/dri"
ls: /dev/dri: No such file or directory      # expected the device to be present

$ sudo podman run --rm --privileged --entrypoint /bin/sh \
    <any-freebsd-image> -c "ls /dev/dri"
card0  renderD128                            # works, but exposes all of devfs
```

The devfs ruleset used above:

```
[devfsrules_jail_gpu=21]
add include $devfsrules_jail
add path dri unhide
add path 'dri/*' unhide
add path drm unhide
add path 'drm/*' unhide
```

### Suggested fix

A `devfs_ruleset` annotation would fit the mechanism that already exists and works (see
the `allow.mlock` / `allow.sysvipc` evidence above), so extending that namespace seems
natural:

```
--annotation org.freebsd.jail.devfs_ruleset=21
```

That would let the operator define a minimal ruleset on the host and hand the container
exactly the nodes it needs, which is the normal FreeBSD idiom and keeps the rest of
devfs hidden.

Honouring the OCI spec's `mounts` entry for a `devfs` mount with a `ruleset=` option
would be an alternative, though podman rejects `type=devfs` before the runtime ever sees
it, so that path needs a podman-side change too.

### Is `--device` a separate bug?

Possibly worth splitting: `podman --device` currently **succeeds silently** while having
no effect. Failing loudly ("device passthrough is not supported on FreeBSD") would have
saved a fair amount of debugging, and would be an improvement even if the annotation
above never lands. Happy to file that against containers/podman instead if that's the
better venue.

### Why it matters beyond my case

This is not specific to one workload — it blocks every GPU-using container on FreeBSD
(transcoding, ML inference, anything touching a render node). FreeBSD's graphics stack
is otherwise fully in place: `drm-66-kmod` provides amdgpu, and `mesa-dri` ships
`radeonsi_drv_video.so`, so `vainfo` reports full H.264/HEVC decode **and encode** on
the host. The container runtime is the only thing in the way.
