#!/bin/sh
# Build and test HarkKit, printing only what matters.
cd "$(dirname "$0")/../Packages/HarkKit" || exit 1
swift test "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E '(error|warning): |✘|Test run with|failed' | sort -u | cut -c1-500 | head -60
