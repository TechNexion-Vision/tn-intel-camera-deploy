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

This branch also needs `--apply-hal-patches`; see [HAL Patches](#hal-patches).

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

## Notes

- Do not reuse the same build directory between branches.
- Camera firmware is not included; the target operating system provides the
  required firmware.
- Upstream Intel camera components remain subject to their respective licenses.

## ASUS RUC-2000H GMSL settings

The `tn_ptl_kernel-6.17-asus` branch installs Camera1 on CSI port0 and Camera2 on CSI port1.
Camera2 uses `max9x b` and Capture8..11; set its BIOS MIPI port to 1.
Use CPHY, two lanes, PPR value/unit 2/4 and Degree 0 for the tested wiring.

Build with the matching `tn_ptl_kernel-6.17-asus` kernel overlay branch, which adds the
ASUS-specific GPIO PWDNB release before MAX9x probe. JSON changes alone
cannot fix a failed hardware probe. Both branches must be published before
a fresh clone can build this configuration.

Four Camera2 sensors probed; `vlsgm2-6` streamed 1280x720 UYVY with the GPIO
fix. Other Camera2 streams, simultaneous capture and suspend/resume remain
unverified. Kernel stop/close timeout messages are a separate open issue.

## HAL Patches

This branch carries `ipu7-camera-hal` fixes in `ipu7-camera-hal-patch/`.
Build with:

```bash
./ptl-camera.sh --all --apply-hal-patches
```

`--apply-hal-patches` applies `ipu7-camera-hal-patch/*.patch` in filename
order to `ptl-camera-out/ipu7-camera-hal` after cloning and before the HAL is
built. A patch that is already applied is skipped; a patch that does not apply
stops the script. Without `--all`, it only patches the existing source and
exits without building or packaging. In a fresh build directory,
`./ptl-camera.sh --all` alone builds the HAL without these fixes.
