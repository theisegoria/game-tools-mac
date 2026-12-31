#!/usr/bin/env python3
"""Warns when a tool checkout is not at the commit in tools.lock.json, or has uncommitted changes. Read-only.
Exits with 2 when a tool's folder is missing, because nothing can be built without it."""
import json, pathlib, subprocess, sys
root = pathlib.Path(__file__).resolve().parent.parent
bad, missing = 0, 0
for tool in json.loads((root / "tools.lock.json").read_text())["tools"]:
    if not tool["linked"]:
        continue
    def git(*args):
        return subprocess.run(["git", "--no-optional-locks", "-C", str(root.parent / tool["folder"]), *args],
                              capture_output=True, text=True).stdout.strip()
    if not (root.parent / tool["folder"]).is_dir():
        print(f"error: the folder \"{tool['folder']}\" is missing beside this one. To get it:\n"
              f"  git clone https://github.com/theisegoria/{tool['repository']}.git \"{root.parent / tool['folder']}\"\n"
              f"  git -C \"{root.parent / tool['folder']}\" checkout {tool['commit']}", file=sys.stderr); missing += 1
        continue
    head = git("rev-parse", "HEAD")
    if head != tool["commit"]:
        print(f"warning: {tool['folder']} is at {head[:7] or 'missing'}, the lock says {tool['commit'][:7]}", file=sys.stderr); bad += 1
    if git("status", "--porcelain"):
        print(f"warning: {tool['folder']} has uncommitted changes", file=sys.stderr); bad += 1
sys.exit(2 if missing else 1 if bad and "--strict" in sys.argv else 0)
