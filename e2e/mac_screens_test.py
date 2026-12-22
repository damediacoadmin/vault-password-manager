#!/usr/bin/env python3
"""Mac screens, without putting anything on screen (Debug app, throwaway test vault):
1. every button, field and menu on the main Mac screens has a name VoiceOver can read;
2. add, edit, trash and restore, import and erase work by finding fields and buttons by those names,
   typing and pressing, the way VoiceOver and keyboard users do.
The windows are drawn off screen. Real VoiceOver and mouse clicks are not used."""
import os
import pathlib
import subprocess

root = pathlib.Path(__file__).resolve().parent.parent
app = root / "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault"
env = dict(os.environ, VAULT_TEST_MODE="1")
ok = True
try:
    out = subprocess.run([str(app)], env=dict(env, VAULT_TEST_A11Y="1"), capture_output=True, text=True, timeout=180).stdout
    screens = [l for l in out.splitlines() if l.startswith("A11Y_SCREEN")]
    for l in out.splitlines():
        if l.startswith("A11Y "): print("FAIL ", l); ok = False
    for l in screens:
        name, controls, unnamed = [p.strip() for p in l[len("A11Y_SCREEN "):].split("|")]
        good = unnamed == "unnamed=0" and controls != "controls=0"
        ok &= good
        print(("PASS " if good else "FAIL "), f"{name}: every control named ({controls.split('=')[1]} checked)")
    if len(screens) < 12 or "A11Y_DONE problems=0" not in out: print("FAIL  accessibility check did not finish"); ok = False

    out = subprocess.run([str(app)], env=dict(env, VAULT_TEST_MAC_FLOWS="1"), capture_output=True, text=True, timeout=180).stdout
    flows = [l for l in out.splitlines() if l.startswith("FLOW ")]
    for l in flows:
        print(l[5:9] + " ", l[10:])
        ok &= l.startswith("FLOW PASS")
    if len(flows) < 7 or "FLOWS_DONE" not in out: print("FAIL  flows did not finish"); ok = False
finally:
    subprocess.run([str(app)], env=dict(env, VAULT_TEST_CLEANUP="1"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)
raise SystemExit(0 if ok else 1)
