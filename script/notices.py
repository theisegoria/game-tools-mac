#!/usr/bin/env python3
"""Collects the notices of the linked tools for the Licenses page. Reads the tools' folders and changes nothing there.
Usage: notices.py <tools.lock.json> <list of files> <Notices.json>"""
import json, pathlib, sys
lock, listed, out = (pathlib.Path(p) for p in sys.argv[1:4])
ids = {tool["folder"]: tool["id"] for tool in json.loads(lock.read_text())["tools"] if tool["linked"]}
notices = {}
for line in listed.read_text().splitlines():
    if not line or line.startswith("#"): continue
    # Only these two names, so no model or weights can come along.
    file = pathlib.Path(line)
    if file.name not in ("NOTICE", "THIRD_PARTY_NOTICES.md"): sys.exit(f"error: {file} is not a notice")
    if file.parent.name not in ids: sys.exit(f"error: {file.parent.name} is not a linked tool in {lock.name}")
    notices.setdefault(ids[file.parent.name], []).append({"name": file.name, "text": file.read_text(encoding="utf-8").strip()})
out.write_text(json.dumps(notices, ensure_ascii=False, indent=1, sort_keys=True) + "\n", encoding="utf-8")
