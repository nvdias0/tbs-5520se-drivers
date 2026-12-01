#!/usr/bin/env bash
#
# this script compiles the DVB driver modules for the tb5520se on the current Raspberry Pi kernel
# drivers are compiled out-of-tree and placed in ../built-modules
#
# Compila os drivers compatíveis com o kernel atual para tb5520se
# Os drivers são compilados para o kernel atual do Raspberry Pi
# Os drivers são colocados em ../built-modules


set -Eeuo pipefail

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || {
	echo "Error: run this script from inside the linux source tree." >&2
	exit 1
}
cd "$ROOT"

KERNEL_RELEASE=${KERNEL_RELEASE:-$(uname -r)}
KERNEL_VERSION=${KERNEL_RELEASE%%+*}
KERNEL_VERSION=${KERNEL_VERSION%%-*}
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
#CACHE_ROOT=${XDG_CACHE_HOME:-$HOME/.cache}/raspberrypi-kernel
CACHE_ROOT=$(realpath -m "$ROOT/../built-modules")
BUILD_DIR=${KBUILD_OUTPUT:-$CACHE_ROOT/tbs5520se-$KERNEL_RELEASE}
BUILD_DIR=$(realpath -m "$BUILD_DIR")
SOURCE_DIR="$BUILD_DIR/src"
KERNEL_BUILD="/lib/modules/$KERNEL_RELEASE/build"
if [[ ! -f "$BUILD_DIR/.config" || ! -f "$BUILD_DIR/Module.symvers" ||
	! -f "$SOURCE_DIR/Kbuild" ]]; then
	echo "Error: driver build directory is not prepared. Run ../d1.prepare-rpi.sh first." >&2
	exit 1
fi

if [[ ! -f "$KERNEL_BUILD/include/config/kernel.release" ||
	$(<"$KERNEL_BUILD/include/config/kernel.release") != "$KERNEL_RELEASE" ]] ||
	! grep -Fxq "#define UTS_RELEASE \"$KERNEL_RELEASE\"" "$KERNEL_BUILD/include/generated/utsrelease.h"; then
	echo "Error: generated kernel release does not match '$KERNEL_RELEASE'; run ../d1.prepare-rpi.sh." >&2
	exit 1
fi

START=$SECONDS
notify_result() {
	local status=$?
	local elapsed=$((SECONDS - START))
	local duration="$((elapsed / 3600))h $(((elapsed % 3600) / 60))m $((elapsed % 60))s"
	local message
	if [[ $status -eq 0 ]]; then
		message="Compiled in $duration"
		echo "[] DONE --> $(date) --> $duration"
	else
		message="Compilation FAILED (rc=$status) after $duration"
		echo "[] FAILED --> $(date) --> $duration --> (exit code $status)" >&2
	fi
	# optional private notification
	# curl -s --max-time 3 -H "Title: $(hostname)" -d "$message" "http://localhost:5555" >/dev/null 2>&1 || true
	return "$status"
}
trap notify_result EXIT

echo "[] START --> $(date) "
# optional private notification
# curl -s --max-time 3 -H "Title: $(hostname)" -d "Compilation started" "http://localhost:5555" >/dev/null 2>&1 || true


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

	MANIFEST="$BUILD_DIR/.tbs5520se-build"
	rm -f "$MANIFEST"

	LOG="/tmp/d2-make-$(date +%F-%H%M%S).log"
	JOBS=${JOBS:-$(nproc)}
	MAKE_ARGS=(-j"$JOBS" ARCH=arm64 M="$SOURCE_DIR" KERNELRELEASE="$KERNEL_RELEASE"
		CONFIG_DVB_SI2183=m CONFIG_MEDIA_TUNER_AV201X=m CONFIG_DVB_USB_TBS5520SE=m)
	if command -v ccache >/dev/null 2>&1; then
		MAKE_ARGS+=(CC="ccache gcc")
	fi

	echo "Building patched DVB driver modules for $KERNEL_RELEASE"
	echo "Build directory: $BUILD_DIR"
	echo "Log: $LOG"
	if ! make -C "$KERNEL_BUILD" "${MAKE_ARGS[@]}" "${MODULE_DIRS[@]}" 2>&1 | tee "$LOG"; then
		echo "Error: module build failed. See $LOG." >&2
		exit 1
	fi

	MODULE_TARGETS=()
	for directory in "${MODULE_DIRS[@]}"; do
		order_file="$SOURCE_DIR/${directory%/}/modules.order"
		if [[ ! -f "$order_file" ]]; then
			echo "Error: Kbuild did not produce $order_file." >&2
			exit 1
		fi
		while IFS= read -r object; do
			[[ -z "$object" ]] && continue
			if [[ "$object" != "${directory}"*.o ]]; then
				echo "Error: unexpected module path in $order_file: $object" >&2
				exit 1
			fi
			MODULE_TARGETS+=("${object%.o}.ko")
		done < "$order_file"
	done
	if [[ ${#MODULE_TARGETS[@]} -eq 0 ]]; then
		echo "Error: no enabled DVB modules found in Kbuild output." >&2
		exit 1
	fi
	TARGET_LIST="$BUILD_DIR/.tbs5520se-targets"
	SYMBOLS_FILE="$BUILD_DIR/.tbs5520se-kernel.symvers"
	printf '%s\n' "${MODULE_TARGETS[@]}" > "$TARGET_LIST"
	awk 'NR == FNR { sub(/\.ko$/, "", $0); rebuilt[$0] = 1; next } !($3 in rebuilt)' \
		"$TARGET_LIST" "$BUILD_DIR/Module.symvers" > "$SYMBOLS_FILE"
	MODPOST_ARGS="-M"
	for setting in MODVERSIONS:m BASIC_MODVERSIONS:b EXTENDED_MODVERSIONS:x MODULE_SRCVERSION_ALL:a; do
		option=${setting%%:*}
		flag=${setting#*:}
		if grep -qx "CONFIG_$option=y" "$BUILD_DIR/.config"; then
			MODPOST_ARGS+=" -$flag"
		fi
	done
	if ! grep -qx 'CONFIG_SECTION_MISMATCH_WARN_ONLY=y' "$BUILD_DIR/.config"; then
		MODPOST_ARGS+=' -E'
	fi
	if grep -qx 'CONFIG_MODULE_ALLOW_MISSING_NAMESPACE_IMPORTS=y' "$BUILD_DIR/.config"; then
		MODPOST_ARGS+=' -N'
	fi
	MODPOST_ARGS+=" -i $SYMBOLS_FILE -T modules.order"
	MODPOST_ARGS+=' -o $@'
	if ! make -C "$KERNEL_BUILD" "${MAKE_ARGS[@]}" "modpost-args=$MODPOST_ARGS" \
		"${MODULE_TARGETS[@]}" 2>&1 | tee -a "$LOG"; then
		echo "Error: module finalization failed. See $LOG." >&2
		exit 1
	fi

	for target in "${REQUIRED_MODULES[@]}"; do
		module="$SOURCE_DIR/$target"
		if [[ ! -f "$module" ]]; then
			echo "Error: expected module was not produced: $module" >&2
			exit 1
		fi
	done

	for target in "${MODULE_TARGETS[@]}"; do
		module="$SOURCE_DIR/$target"
		module_release=$(modinfo -F vermagic "$module" | awk '{print $1}')
		if [[ "$module_release" != "$KERNEL_RELEASE" ]]; then
			echo "Error: $module has vermagic '$module_release', expected '$KERNEL_RELEASE'." >&2
			exit 1
		fi
	done

	PATCH_FILE="$ROOT/../pi_tbs5520se.patch"
	PATCH_HASH=$(sha256sum "$PATCH_FILE" | awk '{print $1}')
	CONFIG_HASH=$(sha256sum "$BUILD_DIR/.config" | awk '{print $1}')
	SYMVERS_HASH=$(sha256sum "$BUILD_DIR/Module.symvers" | awk '{print $1}')
	SOURCE_COMMIT=$(git rev-parse HEAD)
	(
		cd "$SOURCE_DIR"
		sha256sum "${MODULE_TARGETS[@]}" > "$BUILD_DIR/.tbs5520se-modules.sha256"
	)
	MODULES_HASH=$(sha256sum "$BUILD_DIR/.tbs5520se-modules.sha256" | awk '{print $1}')
	printf 'release=%s\nsource_commit=%s\npatch_sha256=%s\nconfig_sha256=%s\nsymvers_sha256=%s\nmodules_sha256=%s\n' \
		"$KERNEL_RELEASE" "$SOURCE_COMMIT" "$PATCH_HASH" "$CONFIG_HASH" "$SYMVERS_HASH" "$MODULES_HASH" > "$MANIFEST"

	echo "Built ${#MODULE_TARGETS[@]} DVB modules with vermagic $KERNEL_RELEASE."
