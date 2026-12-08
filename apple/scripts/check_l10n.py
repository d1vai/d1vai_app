#!/usr/bin/env python3
"""Check that every localizable string used in code is translated in the String Catalog.

Command-line builds do not add new keys to Localizable.xcstrings, so keys are written by hand.
After a build, this compares the keys the compiler extracted (*.stringsdata in DerivedData)
with the catalog and reports keys that are missing, untranslated, or no longer used.

    cd apple
    xcodebuild -project D1V.xcodeproj -scheme D1V -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath build/dd build
    python3 scripts/check_l10n.py            # exits 1 when something is missing
    python3 scripts/check_l10n.py --keys     # also list every key found in code
"""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "D1V", "Resources", "Localizable.xcstrings")
LANGUAGES = ["en", "zh-Hans"]


def code_keys(derived_data):
    keys = {}
    pattern = os.path.join(derived_data, "Build", "Intermediates.noindex", "D1V.build", "**", "*.stringsdata")
    for path in glob.glob(pattern, recursive=True):
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        source = os.path.relpath(data.get("source", path), ROOT)
        for entry in data.get("tables", {}).get("Localizable", []):
            keys.setdefault(entry["key"], set()).add(source)
    return keys


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    derived_data = args[0] if args else os.path.join(ROOT, "build", "dd")
    used = code_keys(derived_data)
    if not used:
        sys.exit(f"No .stringsdata under {derived_data}. Build first (SWIFT_EMIT_LOC_STRINGS is on).")

    with open(CATALOG, encoding="utf-8") as handle:
        strings = json.load(handle).get("strings", {})

    missing = sorted(k for k in used if k not in strings)
    untranslated = []
    for key in sorted(used):
        entry = strings.get(key)
        if entry is None:
            continue
        for language in LANGUAGES:
            unit = entry.get("localizations", {}).get(language, {})
            translated = "variations" in unit or unit.get("stringUnit", {}).get("state") == "translated"
            # The English source text is the key itself unless a variation overrides it.
            if not translated and language != "en":
                untranslated.append((key, language))
    stale = sorted(k for k in strings if k not in used)

    if "--keys" in sys.argv:
        for key in sorted(used):
            print(f"{key!r}  <- {', '.join(sorted(used[key]))}")
    for key in missing:
        print(f"MISSING       {key!r}  ({', '.join(sorted(used[key]))})")
    for key, language in untranslated:
        print(f"UNTRANSLATED  {key!r}  [{language}]")
    for key in stale:
        print(f"UNUSED        {key!r}")
    print(f"{len(used)} keys in code, {len(strings)} in catalog: "
          f"{len(missing)} missing, {len(untranslated)} untranslated, {len(stale)} unused")
    sys.exit(1 if missing or untranslated else 0)


if __name__ == "__main__":
    main()
