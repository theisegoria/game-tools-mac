#!/bin/bash
# Checks a built Release app before a person signs it for others. Reads only, and never opens the app.
# Usage: script/check_release.sh [path of the app]
set -uo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/DerivedData/Build/Products/Release/Game Tools.app}
[ -d "$app" ] || { echo "Missing $app. Run script/build.sh GameToolsApp build Release first." >&2; exit 1; }
bad=0; fail() { echo "FAILED: $1"; bad=1; }
helper="$app/Contents/MacOS/gametools"; resources="$app/Contents/Resources"

codesign --verify --deep --strict "$app" || fail "the signature is broken"
for program in "$app" "$helper"; do
  # Read codesign to completion. An early grep exit can give codesign SIGPIPE
  # and make a valid Developer ID signature fail under pipefail.
  if ! signature=$(codesign -dv "$program" 2>&1); then
    fail "cannot read the signature of $(basename "$program")"
    continue
  fi
  grep -q 'flags=.*runtime' <<< "$signature" || fail "$(basename "$program") has no hardened runtime"
  if ! rights=$(codesign -d --entitlements - --xml "$program" 2>/dev/null); then
    fail "cannot read entitlements for $(basename "$program")"
    continue
  fi
  grep -q get-task-allow <<< "$rights" && fail "$(basename "$program") lets debuggers in"
done
[ -z "$(find "$app" -name '*.dylib')" ] || fail "it holds debug or preview libraries"
private=$(grep -rlF "/Users/" "$app"); [ -z "$private" ] || fail "folders of this Mac are named in: $private"
weights=$(find "$app" -iname '*moge*' -o -iname '*dinov2*' -o -iname '*.mlmodelc' -o -iname '*.mlpackage' -o -iname '*.safetensors')
[ -z "$weights" ] || fail "it holds model weights: $weights"
python3 - "$resources/Notices.json" <<'P' || fail "a linked tool's notice is missing"
import json, pathlib, sys
file = pathlib.Path(sys.argv[1])
if not file.exists(): sys.exit(1)
shown = json.loads(file.read_text())
for tool in json.loads(pathlib.Path("tools.lock.json").read_text())["tools"]:
    for name in ("NOTICE", "THIRD_PARTY_NOTICES.md"):
        file = pathlib.Path("..") / tool["folder"] / name
        if tool["linked"] and file.exists() and {"name": name, "text": file.read_text().strip()} not in shown.get(tool["id"], []): sys.exit(1)
P
[ -s "$resources/LICENSE" ] || fail "the license text is missing"
commands=$(mktemp); trap 'rm -f "$commands"' EXIT
"$helper" docs commands > "$commands" && cmp -s "$commands" docs/COMMANDS.md || fail "its commands differ from docs/COMMANDS.md"
python3 script/check_lock.py --strict || fail "a tool is not at the commit in tools.lock.json, or has uncommitted changes"
# XcodeGen writes the project again for each build, with new random ids each time.
changed=$(git status --porcelain -- ':!GameTools.xcodeproj'); [ -z "$changed" ] || fail "this repository has uncommitted changes: $changed"
echo "Version $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"), $(plutil -extract NSHumanReadableCopyright raw "$app/Contents/Info.plist" || echo "no copyright line")"
echo "Size $(du -sh "$app" | cut -f1), $(lipo -archs "$helper")"
[ $bad = 0 ] && echo "Ready for a person to sign"; exit $bad
