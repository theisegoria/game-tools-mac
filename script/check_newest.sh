#!/bin/bash
# Builds the app, the command line and every editor against the tools as they are on disk now, and says which tools differ from
# tools.lock.json. The lock file stays as it is. It builds in the one build folder, through script/build.sh. Nothing is fetched.
# Usage: script/check_newest.sh [--list]     --list only compares and builds nothing.
# Exit code: 0 when everything builds, 1 when it doesn't or when a tool changed during the build.
set -uo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in ""|--list) ;; *) sed -n '2,5s/^# //p' "$0"; exit 64;; esac

# "show" prints a line for each linked tool; "state" one that changes with any commit or edit.
tools() { python3 - "$1" <<'P'
import hashlib, json, pathlib, subprocess, sys
root = pathlib.Path.cwd()
for tool in json.loads((root / "tools.lock.json").read_text())["tools"]:
    if not tool["linked"]: continue
    def git(*args):
        done = subprocess.run(["git", "--no-optional-locks", "-C", str(root.parent / tool["folder"]), *args], capture_output=True)
        return done.stdout.strip() if done.returncode == 0 else None
    text = lambda *args: (git(*args) or b"").decode()
    head, changes = text("rev-parse", "HEAD"), git("status", "--porcelain") or b""
    if sys.argv[1] == "state":
        print(tool["folder"], head, hashlib.sha256(changes + (git("diff", "HEAD", "--no-ext-diff", "--binary") or b"")).hexdigest(), sep="\t"); continue
    notes = []
    if not head: notes.append("missing on disk")
    elif head != tool["commit"]:
        newer, older = text("rev-list", "--count", f"{tool['commit']}..HEAD"), text("rev-list", "--count", f"HEAD..{tool['commit']}")
        notes.append(f"{head[:7]} on disk" + (f", {newer} commits ahead and {older} behind" if newer and older else ", and it doesn't know the locked commit"))
    if changes: notes.append(f"{len(changes.splitlines())} uncommitted files")
    print(f"{'differs' if notes else 'same':8}{tool['folder']:24}lock {tool['commit'][:7]}" + "".join(f"; {n}" for n in notes))
P
}

tools show || exit 1
[ "${1:-}" = --list ] && exit 0
lock=$(shasum -a 256 tools.lock.json); before=$(tools state)
script/build.sh GameToolsApp build; code=$?
[ "$lock" = "$(shasum -a 256 tools.lock.json)" ] || { echo "FAILED: tools.lock.json changed during the build"; exit 1; }
changed=$(diff <(echo "$before") <(tools state) | sed -n 's/^> \([^	]*\).*/\1/p')
[ -z "$changed" ] || { echo "Not certain: these changed during the build, so run it again: $changed" | tr '\n' ' '; echo; exit 1; }
[ $code = 0 ] || { echo "FAILED: the tools on disk don't build together. tools.lock.json is as it was."; exit 1; }
echo "Everything builds with the tools on disk. tools.lock.json is as it was."
