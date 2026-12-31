#!/usr/bin/env python3
"""Merges string catalogs into one, and stops when one key has two different translations.

The app and the tool editors it hosts all look up text in the main bundle's Localizable table, and a target can hold
only one. So the app's catalog and the tools' catalogs are merged at build time. Nothing is written to a tool repository.

merge_strings.py --compile <resources folder> --temp <folder> <catalog>...   writes en.lproj, ja.lproj
    --list <file> instead of catalogs: one path on each line; a *_text.py filters the catalog after it
merge_strings.py --missing <DerivedData folder> --list <file>                  lists text in the source without an entry
"""
import argparse, glob, json, os, subprocess, sys


def texts(entry, language):
    """What a person reads, without the translation state."""
    def strip(node):
        if isinstance(node, dict):
            return {k: strip(v) for k, v in node.items() if k != "state"}
        return node
    return strip(entry.get("localizations", {}).get(language, {}))


def plain(key):
    return {"stringUnit": {"value": key}}


def merge(catalogs):
    merged, origin, problems = {"sourceLanguage": "en", "version": "1.0", "strings": {}}, {}, []
    for path, catalog in catalogs:
        if catalog.get("sourceLanguage") != "en":
            problems.append(f"{path}: the source language is not English")
        for key, entry in catalog["strings"].items():
            old = merged["strings"].get(key)
            if old is None:
                merged["strings"][key], origin[key] = entry, path
                continue
            for language in ("en", "ja"):
                a, b = texts(old, language), texts(entry, language)
                if language == "en":
                    a, b = a or plain(key), b or plain(key)
                if a != b:
                    problems.append(f'"{key}" has two {language} texts: {json.dumps(a, ensure_ascii=False)} in {origin[key]} '
                                    f"and {json.dumps(b, ensure_ascii=False)} in {path}")
    return merged, problems


def load(path):
    with open(path, encoding="utf-8") as f:
        return path, json.load(f)


def listed(path):
    """The catalogs of a file list, filtered where the list says so. No temporary files: the build's sandbox forbids them."""
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    catalogs, paths, script = [], [], None
    with open(path, encoding="utf-8") as f:
        lines = [x.strip().replace("$(SRCROOT)", root) for x in f]
    for line in lines:
        if not line or line.startswith("#"):
            continue
        if line.endswith(".py"):
            script = line
            continue
        if script:
            # It writes to its output argument, here a pipe. The other catalogs only tell it which keys are taken.
            done = subprocess.run([sys.executable, script, line, "/dev/stdout", *paths], stdout=subprocess.PIPE)
            if done.returncode:
                sys.exit(done.returncode)
            catalogs.append((line, json.loads(done.stdout)))
            script = None
        else:
            catalogs.append(load(line))
        paths.append(line)
    return catalogs


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--compile")
    p.add_argument("--temp")
    p.add_argument("--missing")
    p.add_argument("--list")
    p.add_argument("catalogs", nargs="*")
    a = p.parse_args()
    merged, problems = merge(listed(a.list) if a.list else [load(x) for x in a.catalogs])
    if problems:
        sys.exit("\n".join("error: " + x for x in problems))
    if a.missing:
        keys = set()
        for target in ("GTApp", "GTShell", "StudioEditors", "GameToolsApp"):
            for file in glob.glob(f"{a.missing}/Build/Intermediates.noindex/GameTools.build/*/{target}.build/Objects-normal/*/*.stringsdata"):
                with open(file, encoding="utf-8") as f:
                    for table in json.load(f).get("tables", {}).values():
                        keys.update(x["key"] for x in table)
        missing = sorted(k for k in keys if k and k not in merged["strings"])
        print(json.dumps(missing, ensure_ascii=False, indent=0))
        sys.exit(1 if missing else 0)
    os.makedirs(a.temp, exist_ok=True)
    out = os.path.join(a.temp, "Localizable.xcstrings")
    with open(out, "w", encoding="utf-8") as f:
        json.dump(merged, f, ensure_ascii=False, indent=2, sort_keys=True)
    os.makedirs(a.compile, exist_ok=True)
    sys.exit(subprocess.run(["xcrun", "xcstringstool", "compile", out, "--output-directory", a.compile]).returncode)


if __name__ == "__main__":
    main()
