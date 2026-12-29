#!/bin/sh
# Build HarkKit, printing only errors and warnings.
cd "$(dirname "$0")/../Packages/HarkKit" || exit 1
swift build "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E '^/.*(error|warning): ' | sort -u | cut -c1-330 | head -40
