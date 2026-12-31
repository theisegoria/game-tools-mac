#!/bin/bash
# Runs one heavy command at a time on this Mac: script/locked.sh <command...>. Waits its turn.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
free=$(df -g /System/Volumes/Data | awk 'NR==2 {print $4}')
if [ "$free" -lt 10 ]; then echo "Stopped: only ${free} GB free, 10 GB needed." >&2; exit 1; fi
echo "Runs in $PWD" >&2   # whoever calls it may be somewhere else
exec /usr/bin/lockf -k build/heavy.lock "$@"
