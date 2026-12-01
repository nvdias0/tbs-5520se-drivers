#!/usr/bin/env bash
#
# this script creates a Debian package for the compiled TBS5520SE DVB driver modules
# it validates the build manifest, module checksums, and kernel compatibility before packaging

set -Eeuo pipefail

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || {
	echo "Error: run this script from inside the linux source tree." >&2
	exit 1
}
cd "$ROOT"

KERNEL_RELEASE=${KERNEL_RELEASE:-$(uname -r)}
if [[ $# -ne 0 ]]; then
	echo "Usage: $0" >&2
	exit 2
fi
if [[ ! "$KERNEL_RELEASE" =~ ^[0-9][a-zA-Z0-9.+~-]*$ ]]; then
	echo "Error: invalid kernel release '$KERNEL_RELEASE'." >&2
	exit 1
fi

#CACHE_ROOT=${XDG_CACHE_HOME:-$HOME/.cache}/raspberrypi-kernel
CACHE_ROOT=$(realpath -m "$ROOT/../built-modules")
BUILD_DIR=${KBUILD_OUTPUT:-$CACHE_ROOT/tbs5520se-$KERNEL_RELEASE}
BUILD_DIR=$(realpath -m "$BUILD_DIR")
SOURCE_DIR="$BUILD_DIR/src"
if [[ ! -f "$BUILD_DIR/.config" || ! -f "$BUILD_DIR/Module.symvers" ]]; then
	echo "Error: driver build directory is not prepared. Run ../d1.prepare-rpi.sh first." >&2
	exit 1
fi
MANIFEST="$BUILD_DIR/.tbs5520se-build"
if [[ ! -f "$MANIFEST" ]]; then
	echo "Error: no successful build manifest found. Run ../d2.make.sh first." >&2
	exit 1
fi
PATCH_HASH=$(sha256sum "$ROOT/../pi_tbs5520se.patch" | awk '{print $1}')
CONFIG_HASH=$(sha256sum "$BUILD_DIR/.config" | awk '{print $1}')
SYMVERS_HASH=$(sha256sum "$BUILD_DIR/Module.symvers" | awk '{print $1}')
CHECKSUMS="$BUILD_DIR/.tbs5520se-modules.sha256"
if [[ ! -f "$CHECKSUMS" ]]; then
	echo "Error: module checksums are missing. Run ../d2.make.sh again." >&2
	exit 1
fi
MODULES_HASH=$(sha256sum "$CHECKSUMS" | awk '{print $1}')
SOURCE_COMMIT=$(git rev-parse HEAD)
for expected in \
	"release=$KERNEL_RELEASE" \
	"source_commit=$SOURCE_COMMIT" \
	"patch_sha256=$PATCH_HASH" \
	"config_sha256=$CONFIG_HASH" \
	"symvers_sha256=$SYMVERS_HASH" \
	"modules_sha256=$MODULES_HASH"; do
	if ! grep -Fxq "$expected" "$MANIFEST"; then
		echo "Error: build manifest does not match $expected. Run ../d2.make.sh again." >&2
		exit 1
	fi
done
if [[ ! -f "/lib/modules/$KERNEL_RELEASE/build/Module.symvers" ]] ||
	! cmp -s "$BUILD_DIR/Module.symvers" "/lib/modules/$KERNEL_RELEASE/build/Module.symvers"; then
	echo "Error: build symbol versions do not match installed kernel headers." >&2
	exit 1
fi
if ! (cd "$SOURCE_DIR" && sha256sum --quiet --check "$CHECKSUMS"); then
	echo "Error: compiled module checksums do not match the successful build." >&2
	exit 1
fi

MODULE_DIRS=(
	drivers/media/dvb-core/
	drivers/media/dvb-frontends/
	drivers/media/usb/dvb-usb/
	drivers/media/tuners/
)
REQUIRED_MODULES=(
	drivers/media/dvb-core/dvb-core.ko
	drivers/media/usb/dvb-usb/dvb-usb.ko
	drivers/media/usb/dvb-usb/dvb-usb-tbs5520se.ko
	drivers/media/tuners/si2157.ko
	drivers/media/tuners/av201x.ko
	drivers/media/dvb-frontends/si2183.ko
)

for target in "${REQUIRED_MODULES[@]}"; do
	module="$SOURCE_DIR/$target"
	if [[ ! -f "$module" ]]; then
		echo "Error: missing compiled module: $module. Run ../d2.make.sh first." >&2
		exit 1
	fi
done

MODULES=()
while read -r hash relative_path; do
	valid_path=false
	for directory in "${MODULE_DIRS[@]}"; do
		if [[ "$relative_path" == "$directory"*.ko && "$relative_path" != *../* ]]; then
			valid_path=true
			break
		fi
	done
	if [[ "$valid_path" != true ]]; then
		echo "Error: invalid module path in checksums: $relative_path" >&2
		exit 1
	fi
	MODULES+=("$SOURCE_DIR/$relative_path")
done < "$CHECKSUMS"
if [[ ${#MODULES[@]} -eq 0 ]]; then
	echo "Error: no DVB modules were built. Run ../d2.make.sh first." >&2
	exit 1
fi

stock_vermagic=$(modinfo -k "$KERNEL_RELEASE" -F vermagic dvb_core 2>/dev/null || true)
for module in "${MODULES[@]}"; do
	module_vermagic=$(modinfo -F vermagic "$module")
	module_release=${module_vermagic%% *}
	if [[ "$module_release" != "$KERNEL_RELEASE" ]]; then
		echo "Error: $module has vermagic '$module_release', expected '$KERNEL_RELEASE'." >&2
		exit 1
	fi
	if [[ -n "$stock_vermagic" && "$module_vermagic" != "$stock_vermagic" ]]; then
		echo "Error: $module has different vermagic from the installed DVB core." >&2
		exit 1
	fi
done

if ! readelf -h "$SOURCE_DIR/${REQUIRED_MODULES[0]}" | grep -Eq 'Machine:[[:space:]]+AArch64'; then
	echo "Error: compiled DVB core is not an ARM64 module." >&2
	exit 1
fi

PACKAGE_NAME=tbs5520se-dvb-modules
PACKAGE_VERSION="$KERNEL_RELEASE"
if ! dpkg --validate-version "$PACKAGE_VERSION"; then
	echo "Error: kernel release cannot be used in a Debian package version." >&2
	exit 1
fi
PACKAGE_ROOT="$CACHE_ROOT"
mkdir -p "$PACKAGE_ROOT"
PACKAGE_FILE="$PACKAGE_ROOT/tbs5520se-${PACKAGE_VERSION}_arm64.deb"
PACKAGE_DIR=$(mktemp -d "$PACKAGE_ROOT/.package.XXXXXX")
cleanup_package() {
	rm -rf -- "$PACKAGE_DIR"
}
trap cleanup_package EXIT
mkdir -p "$PACKAGE_DIR/DEBIAN"
DESTINATION="$PACKAGE_DIR/lib/modules/$KERNEL_RELEASE/updates/tbs5520se"
for module in "${MODULES[@]}"; do
	relative_path=${module#"$SOURCE_DIR"/}
	install -D -m 0644 "$module" "$DESTINATION/$relative_path"
done

cat > "$PACKAGE_DIR/DEBIAN/control" <<EOF
Package: $PACKAGE_NAME
Version: $PACKAGE_VERSION
Architecture: arm64
Maintainer: TBS5520SE package builder
Depends: kmod
Section: kernel
Priority: optional
Description: Experimental TBS5520SE DVB modules for kernel $KERNEL_RELEASE
 Rebuilt DVB modules for the specified Raspberry Pi kernel release.
 The firmware is not included. ABI compatibility is not guaranteed.
EOF

cat > "$PACKAGE_DIR/DEBIAN/preinst" <<EOF
#!/bin/sh
set -e
if [ "\$1" = install ] || [ "\$1" = upgrade ]; then
	if [ ! -d /lib/modules/$KERNEL_RELEASE ]; then
		echo "Error: kernel modules directory /lib/modules/$KERNEL_RELEASE is missing." >&2
		exit 1
	fi
	echo "WARNING: these experimental DVB modules target kernel $KERNEL_RELEASE." >&2
	echo "Matching kernel release and vermagic do not guarantee ABI compatibility; other DVB drivers may stop working." >&2
fi
EOF
cat > "$PACKAGE_DIR/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
if [ "\$1" = configure ]; then
	depmod "$KERNEL_RELEASE"
	echo "DVB modules installed for $KERNEL_RELEASE. Firmware must be installed separately; reboot before use."
fi
EOF
cat > "$PACKAGE_DIR/DEBIAN/postrm" <<EOF
#!/bin/sh
set -e
if { [ "\$1" = remove ] || [ "\$1" = upgrade ]; } && [ -d /lib/modules/$KERNEL_RELEASE ]; then
	depmod "$KERNEL_RELEASE"
fi
EOF
chmod 0755 "$PACKAGE_DIR/DEBIAN/preinst" "$PACKAGE_DIR/DEBIAN/postinst" "$PACKAGE_DIR/DEBIAN/postrm"

dpkg-deb --root-owner-group --build "$PACKAGE_DIR" "$PACKAGE_DIR/package.deb"
mv -f -- "$PACKAGE_DIR/package.deb" "$PACKAGE_FILE"
printf 'Created package: %s\nModules: %s\nKernel release: %s\nFirmware: not included\n' \
	"$PACKAGE_FILE" "${#MODULES[@]}" "$KERNEL_RELEASE"
echo
echo "Install with"
echo "sudo dpkg -i $PACKAGE_FILE"
echo
echo "WARNING: matching release and vermagic do not establish ABI compatibility." >&2
