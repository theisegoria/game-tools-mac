#!/usr/bin/env python3
"""Writes Face Animation Studio's text without the entries that the app words differently, ready for merge_strings.py.

One app has one text table, so one key can have only one translation. The tool's catalog is only read.

face_text.py <Face Animation Studio catalog> <output> <catalog already in the app>...
"""
import json, sys

# Read by a person: the other catalog's Japanese word fits here too. Any other clash still stops merge_strings.py.
SHARED = {"Change %@", "Decay", "Export", "Held", "Hold", "Import", "Paused", "Playback", "Preview unavailable", "Set In", "Set Out",
          "Show in Finder", "Start (s)", "Use Sample", "Zoom", "%lld frames",
          "Incomplete or inconsistent Terrain 1.3 volume.",  # only in the kit's link to games
          "Frames",                                          # the count under the viewport. The range has a key of its own, below
          "Accept", "Accept this capture from the iPhone?", "Decline", "Not listening", "Pair iPhone", "Pair iPhone…",
          "Stop Listening",                                  # only in the iPhone pairing, which is left out
          "Show viewport metrics"}                           # only in the tool's own settings window
# Text.xcstrings words these another way: NPCVoice's files do not open yet, and the S-11 head needs its credit where it is chosen.
# "Reaction" and "Frames" have other meanings in other tools, so build rules in targets/face.yml give the tool's views the keys
# "Reaction type" and "Frame range". Both are in Text.xcstrings too.
REPLACED = {"NPCVoice is not linked. Open a speech-info file and attach its spoken WAV.", "Reaction", "Try Textured Bust · S-11"}

source, output, *others = sys.argv[1:]


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


catalog = load(source)
missing = (SHARED | REPLACED) - catalog["strings"].keys()
if missing:
    sys.exit(f"error: {source} no longer has {', '.join(sorted(missing))}. Update face_text.py.")
taken = {key for path in others for key in load(path)["strings"]}
for key in REPLACED | (SHARED & taken):
    del catalog["strings"][key]
with open(output, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
