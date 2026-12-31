#!/bin/bash
# Fails when docs/COMMANDS.md differs from the built command list, or when the list has mistakes.
# --write updates the file. Build first: script/build.sh gametools
set -euo pipefail
cd "$(dirname "$0")/.."
tool=${GAMETOOLS:-build/DerivedData/Build/Products/Debug/gametools}
[ -x "$tool" ] || { echo "Missing $tool. Run script/build.sh gametools first." >&2; exit 1; }
new=$(mktemp); trap 'rm -f "$new"' EXIT
"$tool" docs commands > "$new"
if [ "${1:-}" = --write ]; then cp "$new" docs/COMMANDS.md; echo "docs/COMMANDS.md written"; exit; fi
diff -u docs/COMMANDS.md "$new" && echo "docs/COMMANDS.md is up to date"
