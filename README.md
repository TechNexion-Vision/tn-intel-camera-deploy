# TechNexion Intel IPU7 Camera Deployment for Panther Lake

This repository builds and packages the Intel IPU7 camera stack and the
TechNexion Linux kernel for Panther Lake platforms.

The build process produces a self-contained deployment bundle containing:

- TechNexion Linux kernel Debian package
- Intel IPU7 camera userspace Debian package
- Target installation script

## Branches

| Branch | Kernel | Camera configuration | Kernel overlay branch |
|---|---|---|---|
| `tn_ptl_kernel-6.17` | 6.17 | Standard TechNexion Panther Lake build | `tn_ptl_kernel-6.17` |
| `tn_ptl_kernel-6.17-asus` | 6.17 | ASUS RUC-2000H GMSL port0/port1 | `tn_ptl_kernel-6.17-asus` |
| `tn_ptl_kernel-6.17-biostar` | 6.17 | BIOSTAR BIPTL-IHT, TEVS AR0821 on CSI port 0 | `tn_ptl_kernel-6.17-biostar` |
| `tn_ptl_kernel-6.17-lexcom` | 6.17 | Lexcom-specific build | `tn_ptl_kernel-6.17-lexcom` |
| `tn_ptl_kernel-6.17-jectech` | 6.17 | Jectech VLS-GM2 GMSL, cameras may be left unplugged; V4L2 preview launcher | `tn_ptl_kernel-6.17-jectech` |

Branch names follow `tn_<platform>_kernel-<major.minor>[-<customer>]`:
`<platform>` is the Intel platform (`ptl` = Panther Lake) and
`<major.minor>` is the upstream Linux kernel version built by
`tn-intel-linux-kernel-overlay`. Branches of a retired kernel version are
kept as `archive/<branch>` tags.

Kernel configurations and patches are provided by:

[TechNexion-Vision/tn-intel-linux-kernel-overlay](https://github.com/TechNexion-Vision/tn-intel-linux-kernel-overlay)

The matching kernel overlay branch is pinned by `KERNEL_OVERLAY_BRANCH` in
`ptl-camera.sh`. Before building and bundling, `ptl-camera.sh` checks that the
overlay's `config.sh` builds kernel `KERNEL_VERSION`.

## Build Requirements

Use an Ubuntu x86-64 build host with:

- Git
- Docker
- Debian packaging tools
- Linux kernel build dependencies
- Sufficient disk space for a complete kernel build

The complete build can take a significant amount of time and disk space.

## Build

Clone the branch for the target board into its own working directory, so
build outputs are not mixed:

```bash
git clone --branch tn_ptl_kernel-6.17 \
  https://github.com/TechNexion-Vision/tn-intel-camera-deploy.git \
  tn-intel-camera-deploy-tn_ptl_kernel-6.17

cd tn-intel-camera-deploy-tn_ptl_kernel-6.17
./ptl-camera.sh --all
```

Replace `tn_ptl_kernel-6.17` with another branch from the table above, such as
`tn_ptl_kernel-6.17-lexcom`. Each branch builds with the kernel overlay branch of
the same name.

## Build Process

With `--all`, `ptl-camera.sh` performs the following operations:

1. Clones the Intel IPU7 camera components and the matching kernel overlay.
2. Builds the camera userspace components in Docker.
3. Builds the TechNexion Linux kernel Debian package.
4. Creates the IPU7 camera userspace Debian package.
5. Creates the final deployment bundle.

Running `./ptl-camera.sh` without `--all` only rebuilds the camera package and
deployment bundle from an existing build tree.

## Output

After a successful build:

```text
ptl-camera-out/ipu7-camera-ptl.deb
ptl-camera-out/tn-camera-ptl-k6.17.tar.gz
```

`tn-camera-ptl-k6.17.tar.gz` is the final deployment bundle. It contains:

```text
tn-camera-ptl-k6.17/
├── install.sh
├── ipu7-camera-ptl.deb
└── linux-image-*.deb
```

## Install on the Target

Copy the deployment bundle to the target:

```bash
scp ptl-camera-out/tn-camera-ptl-k6.17.tar.gz <user>@<TARGET_IP>:~/
```

Log in to the target and install it:

```bash
ssh <user>@<TARGET_IP>
tar xf tn-camera-ptl-k6.17.tar.gz
sudo ./tn-camera-ptl-k6.17/install.sh
sudo reboot
```

After rebooting, the target loads the newly installed kernel and IPU7 camera
stack.

## Camera Preview

`launch_video_pipeline_ptl.sh` sets up the camera with `media-ctl` and streams
it with `v4l2-ctl` into GStreamer; the Camera HAL is not used. Only GMSL links
with a camera attached are routed, so any camera may be left unplugged.

```bash
launch_video_pipeline_ptl.sh -ls                  # list cameras and whether each is connected
launch_video_pipeline_ptl.sh vlsgm2-3 1280x720    # preview one camera (default 1280x720 UYVY)
```

`vlsgm2-1` to `vlsgm2-4` are GMSL links A-D on CSI2 port 0, and `vlsgm2-5` to
`vlsgm2-8` are links A-D on CSI2 port 2. To preview several cameras, run one
launcher per camera; cameras on the same CSI2 port must then use the same
resolution. Supported resolutions: 640x480, 1280x720, 1280x960, 1920x1080,
2560x1440 and 2592x1944. Run it from the desktop terminal, or over SSH while a
user is logged in on the target's screen.

## Notes

- Do not reuse the same build directory between branches.
- Camera firmware is not included; the target operating system provides the
  required firmware.
- Upstream Intel camera components remain subject to their respective licenses.
