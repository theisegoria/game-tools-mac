#!/usr/bin/env python3
"""Writes Voxel Octree Baker's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

voxel_text.py <Voxel Octree Baker catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Bytes", "Centre", "Deep water", "Density", "Export", "Incomplete or inconsistent Terrain 1.3 volume.", "Orbit camera", "Output",
          "Rays", "Relief", "Remove", "Save cell centres and materials from this cut as a PLY point cloud.", "Save…", "Saved %@", "Show in Finder", "Use Sample", "View", "Y", "Zoom",
          "Show viewport metrics"}  # only in the tool's own settings window
# The build rules in targets/voxel.yml give these a key of their own, which is in Text.xcstrings.
REPLACED = {"Level", "Measure", "Source", "Water",
            "Preview cancelled"}  # has no Japanese in the tool

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = (SHARED | REPLACED) - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update voxel_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in REPLACED | (SHARED & taken):
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
