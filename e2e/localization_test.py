#!/usr/bin/env python3
"""Spanish: every string in the app's String Catalog has a Spanish translation that keeps its
placeholders and plural markers, has no em or en dashes, and the built apps carry es.lproj."""
import json
import pathlib
import re

root = pathlib.Path(__file__).resolve().parent.parent
ok = True
def check(name, good, extra=""):
    global ok
    ok &= bool(good)
    print(("PASS " if good else "FAIL "), name, extra)

for cat in ["Shared/Localizable.xcstrings", "iOS/Resources/InfoPlist.xcstrings"]:
    strings = json.load(open(root / cat))["strings"]
    words = {k: v for k, v in strings.items() if re.search(r"[A-Za-z]", k)}
    es = {k: v.get("localizations", {}).get("es", {}).get("stringUnit", {}).get("value") for k, v in words.items()}
    missing = [k for k, v in es.items() if not v]
    check(f"{cat}: every string has Spanish ({len(words)})", not missing, " | ".join(missing[:5]))
    ph = lambda s: sorted(re.sub(r"%\d\$", "%", x) for x in re.findall(r"%(?:\d\$)?(?:lld|ld|d|@|f)", s))
    bad = [k for k, v in es.items() if v and ph(k if not strings[k].get("localizations", {}).get("en") else strings[k]["localizations"]["en"]["stringUnit"]["value"]) != ph(v)]
    check(f"{cat}: placeholders kept", not bad, " | ".join(bad[:5]))
    check(f"{cat}: plural markers kept", all("inflect: true" in v for k, v in es.items() if v and "inflect: true" in k))
    check(f"{cat}: no em or en dashes in Spanish", not [v for v in es.values() if v and re.search("[\u2014\u2013]", v)])

for app in ["build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/Resources",
            "build/a11y-dd/Build/Products/Debug-iphonesimulator/Vault.app"]:
    p = root / app / "es.lproj" / "Localizable.strings"
    if (root / app).exists():
        check(f"built app has Spanish: {app.split('/')[-1] if 'Resources' not in app else 'Mac'}", p.exists() and p.stat().st_size > 10000)
raise SystemExit(0 if ok else 1)
