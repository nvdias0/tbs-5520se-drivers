# TBS 5520SE drivers for Raspberry Pi OS

Out-of-tree build scripts and `.deb` packaging for the DVB drivers of the **TBS 5520SE** USB receiver on Raspberry Pi OS (arm64).

The drivers are built for the **currently running kernel**, without building or replacing the kernel image, DTBs or overlays.

> [!WARNING]
> **Experimental. Tested only on a Raspberry Pi 4 (4 GB).**
> The patch changes DVB structures and symbol CRCs. Modules that have not been rebuilt, including drivers outside the four directories built here, may fail to load. Check your other DVB devices before using this on an important system.

  
## Quick-start
If you don't want to compile youself, go directly into **"INSTALLATION"** section.
The deb package is available to download.  
The instructions for downlading the firmware are shown in **"FIRMWARE"** section.

## Contents

- [How it works](#how-it-works)
- [Building](#building)
- [Installation](#installation)
- [Firmware](#firmware)
- [Kernel updates](#kernel-updates)
- [Uninstalling](#uninstalling)
- [Compatibility notes](#compatibility-notes)
- [The patch](#the-patch)
- [Reporting problems](#reporting-problems)
- [Credits](#credits)

## How it works

The scripts use a partial git clone of the Raspberry Pi Linux kernel. The sources are downloaded for the branch and version of the running kernel. Optionally, you can select another branch and version.

| Script | Purpose |
|---|---|
| `build-tbs5520se.sh` | Easy All-in-on build that calls all the other scripts |
| `d0.update-sources.sh` | Downloads or updates the kernel sources |
| `d1.prepare-rpi.sh` | Validates the headers, copies the required sources and applies the patch |
| `d2.make.sh` | Builds the DVB modules out of tree |
| `d3.package.sh` | Validates the build and creates the `.deb` package |

## Building

Run the script `build-tbs5520se.sh` (easy all-in-one build) or call the other scripts step-by-step in the order shown. `d0` can be run from the repository directory or from inside the kernel tree. The other scripts must be run inside the kernel tree.

**Prerequisites**

You need the headers of the target kernel, available in `/lib/modules/$(uname -r)/build`, and the build tools used by the scripts:

```bash
sudo apt install build-essential ccache git patch binutils kmod
```

`build-essential` includes `make`. `ccache` is optional; install it if you want to use it for subsequent builds.

### All-in-one build (easy)

For the default build of the currently running kernel, run this from the repository directory:

```bash
./build-tbs5520se.sh
```

This script takes no arguments. It runs `d0` through `d3` in order, stops if any step fails, and prints the generated package's installation command when successful. The branch and kernel release are selected automatically from the running kernel; use the individual scripts below when you need to specify options.

### Step-by-step build (advanced) 

Alternative step by step advanced build with options

#### 0. Get the sources

From the repository directory:

```bash
./d0.update-sources.sh
```

Or from inside the kernel tree:

```bash
../d0.update-sources.sh
```

**Branch and directory**

- By default, the branch is derived from the running kernel release: `6.18.60+rpt-rpi-v8` uses `rpi-6.18.y`.
- To select another branch, use `--branch NAME`. The target release can still be given as a positional argument:

  ```bash
  ./d0.update-sources.sh --branch rpi-6.18.y 6.18.60
  ```

- A branch without a `major.minor` version is rejected. The directory name is not derived from the target release.
- When run outside a kernel tree, the directory name is derived from the version in the branch: `rpi-6.18.y` or `rpi-6.18-y` maps to `linux-6-18`.
- If that directory does not exist in the current directory, the script asks for confirmation before cloning it.
- If it exists but is not the expected git tree, the script aborts without replacing it.

**Commit selection**

The script searches the main history (`--first-parent`) of the selected branch for the commit that introduced the target version, and checks it out. The checkout is left detached and the selected SHA is displayed. For safety, the script aborts if the tree has local changes.

The script does not change the directory of your shell. **Enter the kernel directory before the next steps:**

```bash
cd linux-6-18
```

#### 1. Prepare the build

```bash
../d1.prepare-rpi.sh
```

This script:

- validates the configuration, `Module.symvers` and release of the headers in `/lib/modules/$(uname -r)/build`;
- copies `drivers`, `include` and the two required private headers to `../built-modules/tbs5520se-$(uname -r)/src`;
- applies the patch **to that copy only**. The `linux-6-18` checkout is not modified.

It aborts if a required sparse source is missing, if compatible metadata is missing, or if any affected DVB driver is built into the kernel (`=y`). It does not run `olddefconfig`, `modules_prepare` or `mrproper`.

#### 2. Build the modules

```bash
../d2.make.sh
```

This script uses the Kbuild installed in `/lib/modules/$(uname -r)/build`, with `M=../built-modules/tbs5520se-$(uname -r)/src`, to build the enabled modules in these directories:

- `dvb-core`
- `dvb-frontends`
- `usb/dvb-usb`
- `tuners`

The include directories of the patched copy take precedence over the installed headers, without forced includes. The log is created in `/tmp`. `modpost` ignores the CRCs of the replaced modules, and each `.ko` is validated with `modinfo` against `uname -r`.

#### 3. Create the package

```bash
../d3.package.sh
```

This script validates the manifest, checksums, `Module.symvers` and `vermagic`, and creates an arm64 `.deb` package under `../built-modules/`. **Nothing is installed.**

The file name includes the kernel release, for example:

```
tbs5520se-6.18.60+rpt-rpi-v8_arm64.deb
```

The Debian package name remains `tbs5520se-dvb-modules`, so it upgrades existing installations of that package.

## Installation

Before installing, read the [compatibility notes](#compatibility-notes). The package must match your running kernel, so check it first:

```bash
uname -r
```

To inspect the package without installing it:

```bash
dpkg-deb -c /path/to/package.deb
```

To install it, for example for **6.18.60**, from the directory containing the package:

```bash
sudo dpkg -i tbs5520se-6.18.60+rpt-rpi-v8_arm64.deb
```

Install the [firmware](#firmware), then **reboot** before using the new DVB stack.

The package:

- puts the modules in `/lib/modules/<kernel release>/updates/tbs5520se/`, preserving their directory structure;
- runs `depmod`;
- does not replace the original system module files.

The module directory of the target release must exist.

## Firmware

**The firmware is not included in the `.deb` package and must be installed separately.** The firmware files do not depend on the kernel build, so you only need to copy them once to `/lib/firmware`.

| File | Description |
|---|---|
| `dvb-usb-id5520se.fw` | USB receiver firmware |
| `dvb-demod-si2183-b60-01.fw` | Demodulator firmware |
| `dvb-tuner-si2157-a30-01.fw` | Possible tuner firmware, depending on the chip revision |

This repository does not redistribute the firmware. Download the archive from TBS and extract it into a new directory:

```bash
wget http://www.tbsdtv.com/download/document/linux/tbs-tuner-firmwares_v1.0.tar.bz2
mkdir tbs-firmware
tar -xjf tbs-tuner-firmwares_v1.0.tar.bz2 -C tbs-firmware
```

Then copy only the files listed above to `/lib/firmware`. You are asked for confirmation before an existing file is overwritten:

```bash
for f in dvb-usb-id5520se.fw dvb-demod-si2183-b60-01.fw dvb-tuner-si2157-a30-01.fw; do
  sudo find "$PWD/tbs-firmware" -name "$f" -exec cp -iv {} /lib/firmware/ \;
done
```
Check that each file was copied. The download uses plain HTTP.

## Kernel updates

Each package is built for **one kernel release**. After a kernel update (for example through `apt upgrade`), build and install a package for the new release, running the new kernel.

The package has the same name for all releases: installing another version replaces the previous version and its modules. If you go back to an older kernel, reinstall the matching package.

## Uninstalling

```bash
sudo dpkg -r tbs5520se-dvb-modules
sudo reboot
```

The package runs `depmod` on removal. It does not restore overwritten files that were not managed by another package.

## Compatibility notes

- `d0` uses the version number of the running kernel to choose an upstream commit. This does **not** identify the exact SHA used to build the installed kernel, and does not guarantee compatibility with changes specific to the Raspberry Pi OS distribution.
- Only install the modules if the headers, configuration, `Module.symvers` and target kernel are compatible.
- The release generated by `make bcm2711_defconfig` may differ from `uname -r` (for example, `6.18.60-v8+` and `6.18.60+rpt-rpi-v8`). The scripts use the configuration and release of the installed kernel.
- Matching `vermagic` strings do not prove binary compatibility.

## The patch

`pi_tbs5520se.patch` contains the changes used to build the TBS 5520SE driver. It is intended to ensure compatibility with the TBS 5520SE receiver.

If you redistribute the package, check the licenses of the modules and comply with the obligation to provide the corresponding sources and patches.

## Reporting problems

Please open an issue and include:

- your Raspberry Pi model and Raspberry Pi OS version;
- the output of `uname -r`, `lsusb` and `sudo dmesg`;
- the build log from `/tmp`, for build problems.

Review the logs and remove any private information before posting them.

## Credits

These drivers are based on patches **initially developed by @smp** (thank you VERY MUCH) several years ago. I made some adjustments, then built the drivers and published them on the LibreELEC forum:
[TBS 5520SE drivers for LE11, LE12, LE13](https://forum.libreelec.tv/thread/27641-rpi4-tbs-5520se-drivers-for-le11-le12-le13/).
I later adapted this work to Raspberry Pi OS and wrote the out-of-tree build and packaging scripts.  
Added some @smp recent improvements.
