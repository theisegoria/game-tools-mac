#!/usr/bin/env python3
"""Writes Neural Cloth Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

cloth_text.py <Neural Cloth Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"%lld of %lld", "Check", "Check Again", "Checking…", "Export", "Fabric", "Frames", "Import", "Leather", "Maximum", "Neural", "Overlay", "Remove", "Result",
          "Shaded", "Training progress",
          "Error",      # not shown: the build turns its one use into "Problem". See targets/cloth.yml
          # Only in the windows and menus of the tool that this app leaves out.
          "Change", "Clear", "Hide Inspector", "Move Down", "Move Up", "Playback", "Samples", "Step", "Volume"}

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = SHARED - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update cloth_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in SHARED & taken:
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
