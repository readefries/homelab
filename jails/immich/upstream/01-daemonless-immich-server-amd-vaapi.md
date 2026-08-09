# Issue draft → https://github.com/daemonless/immich-server/issues

**Title:** Add `mesa-dri` so hardware transcoding works on AMD GPUs (image currently ships Intel-only VAAPI userspace)

---

### Summary

`immich-server` bundles `libva-intel-media-driver`, so the only VAAPI driver in the
image is `iHD_drv_video.so`. On an AMD host that driver can never load, and hardware
transcoding is unavailable even though FreeBSD has everything needed for it.

Adding `mesa-dri` to the image fixes it completely. I built and tested this; details
below.

### Environment

- FreeBSD 15.1-RELEASE, amd64
- AMD Ryzen 7 5825U ("Barcelo", Radeon integrated graphics, `vgapci0` `1002:15e7`)
- podman 5.8.4, ocijail 0.6.0
- `ghcr.io/daemonless/immich-server:3.1.0`
- Host: `drm-66-kmod` (amdgpu), `gpu-firmware-amd-kmod-green-sardine`, `libva` 2.24.1

### Current behaviour

```console
$ podman run --rm --entrypoint /bin/sh ghcr.io/daemonless/immich-server:3.1.0 \
    -c "ls /usr/local/lib/dri/ | grep drv_video"
iHD_drv_video.so
```

Intel-only. `vainfo` cannot initialise on AMD.

### With `mesa-dri` added

```dockerfile
FROM ghcr.io/daemonless/immich-server:3.1.0
RUN pkg install -y mesa-dri libva-utils && pkg clean -ay
```

```console
$ podman run --rm --entrypoint /bin/sh localhost/immich-server-amd:3.1.0 \
    -c "ls /usr/local/lib/dri/ | grep drv_video"
iHD_drv_video.so
r600_drv_video.so
radeonsi_drv_video.so
virtio_gpu_drv_video.so

$ podman run --rm --network=host --privileged --entrypoint /bin/sh \
    localhost/immich-server-amd:3.1.0 \
    -c "vainfo --display drm --device /dev/dri/renderD128"
libva info: VA-API version 1.24.0
libva info: Trying to open /usr/local/lib/dri/radeonsi_drv_video.so
libva info: Found init function __vaDriverInit_1_24
libva info: va_openDriver() returns 0
vainfo: VA-API version: 1.24 (libva 2.24.0)
vainfo: Driver version: Mesa Gallium driver 26.1.5 for AMD Radeon Graphics
                        (radeonsi, renoir, ACO, DRM 3.54, 15.1-RELEASE)
vainfo: Supported profile and entrypoints
      VAProfileMPEG2Simple            : VAEntrypointVLD
      VAProfileMPEG2Main              : VAEntrypointVLD
      VAProfileVC1Simple              : VAEntrypointVLD
      VAProfileVC1Main                : VAEntrypointVLD
      VAProfileVC1Advanced            : VAEntrypointVLD
      VAProfileH264ConstrainedBaseline: VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileH264Main               : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileH264High               : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileHEVCMain               : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileHEVCMain10             : VAEntrypointVLD, VAEntrypointEncSlice
      VAProfileJPEGBaseline           : VAEntrypointVLD
      VAProfileVP9Profile0            : VAEntrypointVLD
      VAProfileVP9Profile2            : VAEntrypointVLD
      VAProfileNone                   : VAEntrypointVideoProc
```

H.264 and HEVC **encode** (`VAEntrypointEncSlice`) are both available — the entrypoints
Immich's transcoding actually needs.

### Suggested fix

Add `mesa-dri` to the server image's package list. Either is fine from my side:

- **In the base image.** Simplest for users, and it makes the image work on both
  vendors out of the box.
- **An `-amd` variant tag**, mirroring the existing `no-avx` variant of `immich-ml`, if
  the size increase is unwelcome. (`mesa-dri` pulls LLVM; my derived image went 6.44 GB
  → 6.61 GB, so roughly +170 MB.)

Happy to open a PR if you tell me which shape you'd prefer.

### Note on where `radeonsi_drv_video.so` lives

It is in `mesa-dri`, not a separate package. The old `graphics/mesa-gallium-va` port was
merged into `graphics/mesa-dri` on 2026-06-15, so searching pkg for a standalone VAAPI
package finds nothing and it's easy to conclude FreeBSD has no AMD VAAPI driver. It
does.

### Unrelated caveat, for context

The `--privileged` above is not about this image — it is the only way I found to get
`/dev/dri` into an ocijail container at all (`--device` is silently ignored). I'm
filing that separately against ocijail; it does not affect this request, since with
`mesa-dri` present the driver initialises correctly once the device is visible by any
means.
