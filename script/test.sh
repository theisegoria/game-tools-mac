#!/bin/bash
# Runs every GTCore test: all suites together, then the one test that blocks every thread, alone.
# Logs: build/logs/core-all.log and build/logs/core-alone.log
cd "$(dirname "$0")/.." && mkdir -p build/logs || exit 1
swift test > build/logs/core-all.log 2>&1; a=$?
GT_ALONE=1 swift test --skip-build --filter blockedThreadsDoNotBlockPings > build/logs/core-alone.log 2>&1; b=$?
grep -hE 'error:|✘|Test run with' build/logs/core-all.log build/logs/core-alone.log | cut -c1-220 | tail -30
echo "together $a, alone $b"
[ $a -eq 0 ] && [ $b -eq 0 ]
