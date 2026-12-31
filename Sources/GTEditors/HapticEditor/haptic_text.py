#!/usr/bin/env python3
"""Writes Haptic Composer's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

haptic_text.py <Haptic Composer catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the app's Japanese word for a material, マテリアル, fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Add Material", "Any material", "Choose a JSON array of material presets.", "Material", "Material A", "Material B", "Materials",
          "Press materials", "Select a material to edit its properties."}

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = SHARED - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update haptic_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in SHARED & taken:
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
