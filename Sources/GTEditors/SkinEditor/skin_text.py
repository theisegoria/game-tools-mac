#!/usr/bin/env python3
"""Writes Neural Skin Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

skin_text.py <Neural Skin Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Clear", "Export", "Force", "Import", "Material", "Metal is unavailable on this Mac.", "Method", "Sample", "Show in Finder",
          "Try Again", "Use Sample", "Zoom", "Invalid material brush history.", "Material brush", "Paint material",
          "Error",                  # heads one column of the point load table. Here it is a measured difference, not a failure
          "Show viewport metrics"}  # only in the tool's own settings window

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = SHARED - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update skin_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in SHARED & taken:
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
