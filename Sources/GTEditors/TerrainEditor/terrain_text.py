#!/usr/bin/env python3
"""Writes Terrain Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

terrain_text.py <Terrain Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"%lld × %lld", "Material", "Materials", "Peak", "Remove", "Step", "Strength", "Water",
          "Decline"}  # only in the iPhone pairing, which is left out
# Text.xcstrings says that this switch is not available here.
REPLACED = {"U-Net preview"}

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = (SHARED | REPLACED) - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update terrain_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in REPLACED | (SHARED & taken):
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
