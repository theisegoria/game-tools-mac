#!/bin/bash
# Builds or tests one scheme, one at a time on this Mac.
# Usage: script/build.sh <scheme> [build|test] [Debug|Release] [extra xcodebuild arguments]
# The full log goes to build/logs/<scheme>-<action>.log; only errors and the result are printed.
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${GT_LOCKED:-}" != 1 ]; then GT_LOCKED=1 exec script/locked.sh "$0" "$@"; fi
scheme=${1:?scheme}; action=${2:-build}; config=${3:-Debug}; shift; shift || true; shift || true
mkdir -p build/logs; log="build/logs/$scheme-$action.log"
python3 script/check_lock.py || exit 1   # a tool's folder is missing
xcodegen generate --quiet || exit 1
xcodebuild -project GameTools.xcodeproj -scheme "$scheme" -configuration "$config" \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -jobs 6 "$@" "$action" > "$log" 2>&1
code=$?
grep -E 'error:|warning: .*game-tools|✘|Test run with|Executed [0-9]+ test|\*\* ' "$log" | sort -u | cut -c1-300 | head -40
echo "exit $code, log $log"; exit $code
