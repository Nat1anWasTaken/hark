#!/bin/sh
# Build the app: Scripts/build.sh [Debug|Release|Demo] [SETTING=value ...].
# Prints its path. DESTINATION=generic/platform=macOS builds for Intel too.
cd "$(dirname "$0")/.." || exit 1
config=${1:-Debug}
[ $# -gt 0 ] && shift
mkdir -p build
xcodegen -q --use-cache || exit 1
xcodebuild -project Hark.xcodeproj -scheme Hark -configuration "$config" -derivedDataPath build \
  -destination "${DESTINATION:-platform=macOS,arch=arm64}" COMPILER_INDEX_STORE_ENABLE=NO "$@" build >build/log.txt 2>&1
status=$?
grep -E '(error|warning): ' build/log.txt | grep -v appintents | sort -u | cut -c1-400 | head -40
[ $status = 0 ] && echo "$PWD/build/Build/Products/$config/Hark.app"
exit $status
