#!/usr/bin/env bash
#
# Update/select the sparse kernel sources used to build the TBS5520SE DVB modules.
#
# From the directory that holds these scripts:
#   ./d0.update-sources.sh [--branch BRANCH] [kernel-release]
# The script uses ./linux-MAJOR-MINOR, or offers to clone it if it is missing.
#
# Later runs (after a kernel update):
#   cd linux-MAJOR-MINOR
#   ../d0.update-sources.sh [--branch BRANCH] [kernel-release]
#
# Optional environment:
#   SINCE=YYYY-MM-DD      first history cut-off to fetch (default: 2026-10-30)
#   MIN_SINCE=YYYY-MM-DD  never go back further than this (default: 2026-08-01)

set -Eeuo pipefail

EXPECTED_REMOTE="https://github.com/raspberrypi/linux"
SINCE=${SINCE:-2026-10-30}
MIN_SINCE=${MIN_SINCE:-2026-08-01}

usage() {
	echo "Usage: $0 [--branch BRANCH] [--source-dir-file FILE] [kernel-release]" >&2
	exit 2
}

RUNNING_RELEASE=$(uname -r)
KERNEL_RELEASE=
BRANCH=
SOURCE_DIR_FILE=
while [[ $# -gt 0 ]]; do
	case $1 in
		--branch)
			[[ $# -ge 2 && -n "$2" && -z "$BRANCH" ]] || usage
			BRANCH=$2
			shift 2
			;;
		--source-dir-file)
			[[ $# -ge 2 && -n "$2" && -z "$SOURCE_DIR_FILE" ]] || usage
			SOURCE_DIR_FILE=$2
			shift 2
			;;
		-*) usage ;;
		*)
			[[ -z "$KERNEL_RELEASE" && -n "$1" ]] || usage
			KERNEL_RELEASE=$1
			shift
			;;
	esac
done
if [[ -n "$SOURCE_DIR_FILE" ]]; then
	SOURCE_DIR_FILE=$(realpath -m -- "$SOURCE_DIR_FILE")
fi
KERNEL_RELEASE=${KERNEL_RELEASE:-$RUNNING_RELEASE}
if [[ ! "$KERNEL_RELEASE" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
	echo "Error: cannot read a Linux version from '$KERNEL_RELEASE'." >&2
	exit 1
fi
VERSION=${BASH_REMATCH[1]}
PATCHLEVEL=${BASH_REMATCH[2]}
SUBLEVEL=${BASH_REMATCH[3]}
TARGET_VERSION="$VERSION.$PATCHLEVEL.$SUBLEVEL"

if [[ -z "$BRANCH" ]]; then
	if [[ ! "$RUNNING_RELEASE" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
		echo "Error: cannot derive a branch from running kernel release '$RUNNING_RELEASE'; specify --branch." >&2
		exit 1
	fi
	BRANCH="rpi-${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.y"
fi
if ! git check-ref-format "refs/heads/$BRANCH"; then
	echo "Error: invalid branch name '$BRANCH'." >&2
	exit 1
fi
if [[ ! "$BRANCH" =~ (^|[^0-9])([0-9]+)\.([0-9]+)($|[^0-9]) ]]; then
	echo "Error: cannot derive a source directory from branch '$BRANCH'; specify a branch containing a major.minor version." >&2
	exit 1
fi
SOURCE_DIR="linux-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"

# Only what the patch and the external module build need.
SPARSE_PATHS=(
	/Makefile
	/drivers/media/dvb-core/
	/drivers/media/dvb-frontends/
	/drivers/media/tuners/
	/drivers/media/usb/dvb-usb/
	/drivers/media/common/ttpci-eeprom.h
	/drivers/media/usb/dvb-usb-v2/dvb_usb.h
	/include/media/dvb_frontend.h
	/include/uapi/linux/dvb/frontend.h
)

ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)
ACTUAL_REMOTE=$(git remote get-url origin 2>/dev/null || true)
if [[ -z "$ROOT" || "$ACTUAL_REMOTE" != "$EXPECTED_REMOTE" ]]; then
	if [[ ! -e "$SOURCE_DIR" && ! -L "$SOURCE_DIR" ]]; then
		echo "Kernel source tree $SOURCE_DIR not found in the current directory."
		if [[ ! -t 0 ]]; then
			echo "Error: interactive confirmation is required to clone $SOURCE_DIR." >&2
			exit 1
		fi
		read -r -p "Clone Raspberry Pi Linux into $SOURCE_DIR? [y/N] " answer || {
			echo "Clone cancelled." >&2
			exit 1
		}
		if [[ ! "$answer" =~ ^[Yy]$ ]]; then
			echo "Clone cancelled."
			exit 1
		fi
		git clone --depth=1 --filter=blob:none --sparse --branch "$BRANCH" \
			"$EXPECTED_REMOTE" "$SOURCE_DIR"
	fi

	if [[ ! -d "$SOURCE_DIR" ]]; then
		echo "Error: $SOURCE_DIR exists but is not a directory." >&2
		exit 1
	fi
	TREE_DIR=$(cd "$SOURCE_DIR" && pwd -P)
	ROOT=$(git -C "$TREE_DIR" rev-parse --show-toplevel 2>/dev/null || true)
	if [[ -z "$ROOT" || $(realpath -e "$ROOT") != "$TREE_DIR" ]]; then
		echo "Error: $SOURCE_DIR is not a Git working tree root." >&2
		exit 1
	fi
fi
cd "$ROOT"

ACTUAL_REMOTE=$(git remote get-url origin 2>/dev/null || true)
if [[ "$ACTUAL_REMOTE" != "$EXPECTED_REMOTE" ]]; then
	echo "Error: expected origin $EXPECTED_REMOTE, found '${ACTUAL_REMOTE:-none}'." >&2
	exit 1
fi

if [[ -n $(git status --porcelain --untracked-files=all) ]]; then
	echo "Error: the source tree has local changes. Commit or move them before updating." >&2
	git status --short
	exit 1
fi

# Keep the sparse list in sync with this script (idempotent, cheap).
git sparse-checkout set --no-cone "${SPARSE_PATHS[@]}"

REMOTE_REF="refs/remotes/origin/$BRANCH"
REFSPEC="+refs/heads/$BRANCH:$REMOTE_REF"
printf 'Target: %s (branch %s)\n' "$TARGET_VERSION" "$BRANCH"

fetch_since() {
	echo "Fetching history since $SINCE (commits and trees only; blobs on demand) ..."
	git fetch --shallow-since="$SINCE" --filter=blob:none origin "$REFSPEC"
}

MAKEFILE_PATTERN="^SUBLEVEL[[:space:]]*=[[:space:]]*${SUBLEVEL}[[:space:]]*$"
find_target_commit() {
	local commit commit_version
	while IFS= read -r commit; do
		commit_version=$(git show "$commit:Makefile" | awk -F= '
			/^(VERSION|PATCHLEVEL|SUBLEVEL)[[:space:]]*=/ {
				key = $1
				gsub(/[[:space:]]/, "", key)
				value = $2
				gsub(/[[:space:]]/, "", value)
				versions[key] = value
			}
			END { printf "%s.%s.%s", versions["VERSION"], versions["PATCHLEVEL"], versions["SUBLEVEL"] }
		')
		if [[ "$commit_version" == "$TARGET_VERSION" ]]; then
			printf '%s' "$commit"
			return 0
		fi
	done < <(git log --first-parent "$REMOTE_REF" --format=%H -G "$MAKEFILE_PATTERN" -- Makefile)
	return 1
}

fetch_since
TARGET_COMMIT=$(find_target_commit || true)

while [[ -z "$TARGET_COMMIT" ]]; do
	NEW_SINCE=$(date -d "$SINCE -14 days" +%F)
	if [[ "$NEW_SINCE" < "$MIN_SINCE" ]]; then
		echo "Error: $TARGET_VERSION not found in $BRANCH history since $MIN_SINCE." >&2
		echo "Raise MIN_SINCE (or check that the kernel release matches this branch)." >&2
		exit 1
	fi
	SINCE=$NEW_SINCE
	echo "Version not in fetched history yet; moving back to $SINCE."
	fetch_since
	TARGET_COMMIT=$(find_target_commit || true)
done

printf 'Selected Raspberry Pi branch commit: %s\n' "$TARGET_COMMIT"
git checkout --detach "$TARGET_COMMIT"
printf 'Source commit: %s\nKernel release requested: %s\nChecked out: %s\n' \
	"$TARGET_COMMIT" "$KERNEL_RELEASE" "$TARGET_VERSION"
if [[ -n "$SOURCE_DIR_FILE" ]]; then
	printf '%s\n' "$ROOT" > "$SOURCE_DIR_FILE"
fi
echo "Next: apply ../pi_tbs5520se.patch and build (d1/d2 for the external module build)."
