#!/bin/bash
# Copies the shared extension code (chrome-extension/) into the Safari web extension's resources,
# with a Safari manifest. Xcode runs this when it builds the VaultSafari target; it can also be run
# by hand:  scripts/build-safari-extension.sh OUTPUT_FOLDER
# Safari differences: no Chrome key or minimum version, a background page (it empties the
# clipboard itself, so no offscreen page), and no Chrome-only permissions.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?output folder}"
mkdir -p "$OUT"
rsync -a --delete --exclude README.md --exclude .DS_Store --exclude 'offscreen.*' --exclude manifest.json \
  --exclude '_*' "$ROOT/chrome-extension/" "$OUT/ext-tmp/"
# Resources sit at the top of the appex's Resources folder, next to anything Xcode put there.
cp -R "$OUT/ext-tmp/." "$OUT/"
rm -rf "$OUT/ext-tmp"
/usr/bin/python3 - "$ROOT/chrome-extension/manifest.json" "$OUT/manifest.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
for k in ("key", "minimum_chrome_version"):
    m.pop(k, None)
m["permissions"] = [p for p in m["permissions"] if p not in ("offscreen", "idle")]
m["background"] = {"scripts": ["background.js"], "type": "module", "persistent": False}
m["browser_specific_settings"] = {"safari": {"strict_min_version": "18.0"}}
json.dump(m, open(sys.argv[2], "w"), indent=2)
open(sys.argv[2], "a").write("\n")
PY
