#!/usr/bin/env bash
#
# All in on script to :
# 	1. create / refresh linux source code
# 	2. compile tbs 5520se modules
# 	3. generate deb package
#
# Run from the directory containing this script.
#
# Creates directories and files as needed for the build process.
#	- linux-*.**       the Linux source tree used for building the modules
#	- built-modules    the directory where the compiled modules are placed
#	- *.deb            the generated Debian package for the modules
#
# Receives NO parameters

set -Eeuo pipefail

if [[ $# -ne 0 ]]; then
	echo "Usage: $0 (no arguments; run the individual scripts to set options)." >&2
	exit 1
fi

# Create a temporary file to store the source directory path provided by d0
# and removes the temporary source directory file on exit
SOURCE_DIR_FILE=$(mktemp)
trap 'rm -f -- "$SOURCE_DIR_FILE"' EXIT

# Update/select the Linux source tree and retrieve its actual path from d0.
echo "*************************************************************"
./d0.update-sources.sh --source-dir-file "$SOURCE_DIR_FILE"
if ! IFS= read -r SOURCE_DIR < "$SOURCE_DIR_FILE" ||
	[[ "$SOURCE_DIR" != /* || ! -d "$SOURCE_DIR" ]]; then
	echo "Error: d0 did not provide a valid absolute source directory." >&2
	exit 1
fi
cd "$SOURCE_DIR"

# Prepare the Raspberry Pi kernel source
echo "*************************************************************"
../d1.prepare-rpi.sh

# Compile the TBS 5520se modules
echo "*************************************************************"
../d2.make.sh

# Generate the Debian package for the compiled modules
echo "*************************************************************"
../d3.package.sh