#!/usr/bin/env bash
#
# this script prepares the Raspberry Pi kernel source tree for building the tb5520se DVB driver modules
# it checks for the correct kernel version, required configuration options, and applies necessary patches
# the patched source is staged in a temporary directory for out-of-tree compilation

set -Eeuo pipefail

EXPECTED_REMOTE="https://github.com/raspberrypi/linux"
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || {
	echo "Error: run this script from inside the linux source tree." >&2
	exit 1
}
cd "$ROOT"

ACTUAL_REMOTE=$(git remote get-url origin 2>/dev/null || true)
if [[ "$ACTUAL_REMOTE" != "$EXPECTED_REMOTE" ]]; then
	echo "Error: expected origin $EXPECTED_REMOTE, found '${ACTUAL_REMOTE:-none}'." >&2
	exit 1
fi

KERNEL_RELEASE=${KERNEL_RELEASE:-$(uname -r)}
KERNEL_VERSION=${KERNEL_RELEASE%%+*}
KERNEL_VERSION=${KERNEL_VERSION%%-*}
if [[ ! "$KERNEL_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
	echo "Error: cannot read a Linux version from '$KERNEL_RELEASE'." >&2
	exit 1
fi
SOURCE_VERSION=$(awk -F= '
	/^(VERSION|PATCHLEVEL|SUBLEVEL)[[:space:]]*=/ {
		key = $1
		gsub(/[[:space:]]/, "", key)
		value = $2
		gsub(/[[:space:]]/, "", value)
		versions[key] = value
	}
	END { printf "%s.%s.%s", versions["VERSION"], versions["PATCHLEVEL"], versions["SUBLEVEL"] }
' "$ROOT/Makefile")
if [[ "$SOURCE_VERSION" != "$KERNEL_VERSION" ]]; then
	echo "Error: source release $SOURCE_VERSION does not match target $KERNEL_VERSION; run ../d0.update-sources.sh first." >&2
	exit 1
fi

KERNEL_BUILD="/lib/modules/$KERNEL_RELEASE/build"
if [[ ! -f "$KERNEL_BUILD/Module.symvers" ||
	! -r "$KERNEL_BUILD/.config" ||
	! -r "$KERNEL_BUILD/include/config/kernel.release" ||
	$(<"$KERNEL_BUILD/include/config/kernel.release") != "$KERNEL_RELEASE" ]]; then
	echo "Error: complete matching kernel build headers not found under $KERNEL_BUILD." >&2
	exit 1
fi
CONFIG_SOURCE="$KERNEL_BUILD/.config"

CACHE_ROOT=$(realpath -m "$ROOT/../built-modules")
BUILD_DIR=$(realpath -m "${KBUILD_OUTPUT:-$CACHE_ROOT/tbs5520se-$KERNEL_RELEASE}")
if [[ "$BUILD_DIR" == / || "$BUILD_DIR" == "$ROOT" ||
	"$BUILD_DIR" == "$ROOT/"* || "$ROOT" == "$BUILD_DIR/"* ]]; then
	echo "Error: KBUILD_OUTPUT must not be the filesystem root or overlap the source tree." >&2
	exit 1
fi
SOURCE_DIR="$BUILD_DIR/src"
PATCH_FILE="$ROOT/../pi_tbs5520se.patch"
if [[ ! -r "$PATCH_FILE" ]]; then
	echo "Error: patch not found at $PATCH_FILE." >&2
	exit 1
fi

for required_source in \
	drivers/media/common/ttpci-eeprom.h \
	drivers/media/usb/dvb-usb-v2/dvb_usb.h; do
	if [[ ! -r "$ROOT/$required_source" ]]; then
		echo "Error: required sparse-checkout file is missing: $required_source; run ../d0.update-sources.sh." >&2
		exit 1
	fi
done

for option in DVB_CORE DVB_USB MEDIA_TUNER_SI2157; do
	if ! grep -qx "CONFIG_$option=m" "$CONFIG_SOURCE"; then
		echo "Error: CONFIG_$option must be enabled as a module in the installed kernel config." >&2
		exit 1
	fi
done

mkdir -p "$BUILD_DIR"
STAGING_DIR=$(mktemp -d "$BUILD_DIR/.src.XXXXXX")
cleanup_staging() {
	if [[ -n ${STAGING_DIR:-} && -d "$STAGING_DIR" ]]; then
		rm -rf -- "$STAGING_DIR"
	fi
}
trap cleanup_staging EXIT

cp -a "$ROOT/drivers" "$ROOT/include" "$STAGING_DIR/"
install -D -m 0644 "$ROOT/drivers/media/common/ttpci-eeprom.h" \
	"$STAGING_DIR/drivers/media/common/ttpci-eeprom.h"
install -D -m 0644 "$ROOT/drivers/media/usb/dvb-usb-v2/dvb_usb.h" \
	"$STAGING_DIR/drivers/media/usb/dvb-usb-v2/dvb_usb.h"

if ! patch --force --dry-run --batch --forward -p1 -d "$STAGING_DIR" -i "$PATCH_FILE" >/dev/null 2>&1; then
	echo "Error: patch does not apply cleanly to this source revision." >&2
	exit 1
fi
patch --force --batch --forward -p1 -d "$STAGING_DIR" -i "$PATCH_FILE"

for symbol_file in \
	"DVB_USB_TBS5520SE:drivers/media/usb/dvb-usb/Kconfig" \
	"DVB_SI2183:drivers/media/dvb-frontends/Kconfig" \
	"MEDIA_TUNER_AV201X:drivers/media/tuners/Kconfig"; do
	symbol=${symbol_file%%:*}
	file=${symbol_file#*:}
	if ! grep -Eq "^config[[:space:]]+$symbol([[:space:]]|$)" "$STAGING_DIR/$file"; then
		echo "Error: patch did not define $symbol in $file." >&2
		exit 1
	fi
done

while IFS= read -r option; do
	if grep -qx "CONFIG_$option=y" "$CONFIG_SOURCE"; then
		echo "Error: CONFIG_$option is built into the running kernel; driver-only replacement is unsafe." >&2
		exit 1
	fi
done < <(
	for makefile in \
		drivers/media/dvb-core/Makefile \
		drivers/media/dvb-frontends/Makefile \
		drivers/media/usb/dvb-usb/Makefile \
		drivers/media/tuners/Makefile; do
		sed -nE 's/^obj-\$\(CONFIG_([A-Z0-9_]+)\).*/\1/p' "$STAGING_DIR/$makefile"
	done | sort -u
)

cat > "$STAGING_DIR/Kbuild" <<'EOF'
obj-m += drivers/media/dvb-core/
obj-m += drivers/media/dvb-frontends/
obj-m += drivers/media/usb/dvb-usb/
obj-m += drivers/media/tuners/

LINUXINCLUDE := -I$(src)/include/uapi -I$(src)/include $(LINUXINCLUDE)
subdir-ccflags-y += -I$(src)/include \
	-I$(src)/include/uapi \
	-I$(src)/drivers/media/dvb-core \
	-I$(src)/drivers/media/dvb-frontends \
	-I$(src)/drivers/media/tuners \
	-I$(src)/drivers/media/usb/dvb-usb \
	-I$(src)/drivers/media/usb/dvb-usb-v2 \
	-I$(src)/drivers/media/common
subdir-ccflags-y += -DCONFIG_DVB_SI2183_MODULE=1 \
	-DCONFIG_MEDIA_TUNER_AV201X_MODULE=1 \
	-DCONFIG_DVB_USB_TBS5520SE_MODULE=1
EOF

rm -f "$BUILD_DIR/.tbs5520se-build"
cp "$CONFIG_SOURCE" "$BUILD_DIR/.config"
if [[ ! -f "$BUILD_DIR/Module.symvers" ]]; then
	cp "$KERNEL_BUILD/Module.symvers" "$BUILD_DIR/Module.symvers"
elif ! cmp -s "$BUILD_DIR/Module.symvers" "$KERNEL_BUILD/Module.symvers"; then
	echo "Error: cached Module.symvers differs from installed headers; use a new KBUILD_OUTPUT directory." >&2
	exit 1
fi

rm -rf -- "$SOURCE_DIR"
mv "$STAGING_DIR" "$SOURCE_DIR"
STAGING_DIR=

printf 'Kernel release: %s\nBuild directory: %s\nPatched source copy: %s\n' \
	"$KERNEL_RELEASE" "$BUILD_DIR" "$SOURCE_DIR"
echo "Prepared out-of-tree DVB module sources. Next: ../d2.make.sh"
