#!/usr/bin/env python3
"""Writes Neural Motion Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

motion_text.py <Neural Motion Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Check", "Clear", "Export", "Format", "Import", "Metal is unavailable on this Mac.", "Preview pose", "Rate", "Sample",
          "Show in Finder", "Try Again", "Use Sample", "Zoom",
          "Accept", "Decline", "Pair iPhone", "Pair iPhone…",  # only in the iPhone pairing, which is left out
          "Contact pairs",                                     # only in the timing study, which does not open here
          "Show viewport metrics"}                             # only in the tool's own settings window
# This tool means feet on the ground, and fitting the view. The build rules in targets/motion.yml give these a key of their own, in Text.xcstrings.
REPLACED = {"Contacts", "Fit"}

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = (SHARED | REPLACED) - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update motion_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in REPLACED | (SHARED & taken):
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
