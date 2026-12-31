#!/usr/bin/env python3
"""Writes Neural Light Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

light_text.py <Neural Light Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Export", "Move earlier", "Move later", "Remove", "Show in Finder", "Try Again", "Use Sample", "Y", "Zoom",
          "Original",               # only in the results of a pose bake, which this editor does not show
          "Decline",                # only in the iPhone pairing, which is left out
          "Show viewport metrics"}  # only in the tool's own settings window

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = SHARED - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update light_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in SHARED & taken:
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
