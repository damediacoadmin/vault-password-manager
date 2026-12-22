#!/usr/bin/env python3
"""Safari bridge: the Safari web extension is built into the Mac app, sandboxed, signed with Vault's
app group, and carries the shared extension code with a Safari manifest. The Mac app listens for it
on a socket in the app group folder and refuses any process that is not that signed extension.
(Safari itself is not driven here: safaridriver needs a one-time admin setting on the Mac.)"""
import json
import os
import pathlib
import plistlib
import re
import socket
import subprocess
import time

root = pathlib.Path(__file__).resolve().parent.parent
bundle = root / "build/security-audit-dd/Build/Products/Debug/Vault.app"
app = bundle / "Contents/MacOS/Vault"
appex = bundle / "Contents/PlugIns/VaultSafari.appex"
results = []

def check(name, ok, detail=""):
    results.append(("PASS  " if ok else "FAIL  ") + name + (f"  {detail}" if detail else ""))

def entitlements(path):
    out = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(path)], capture_output=True).stdout
    return plistlib.loads(out) if out.strip() else {}

info = plistlib.load(open(appex / "Contents/Info.plist", "rb"))
check("Safari extension is inside the Mac app", appex.exists())
check("it is a Safari web extension", info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.Safari.web-extension")
ent = entitlements(appex)
groups = ent.get("com.apple.security.application-groups", [])
check("it runs sandboxed", ent.get("com.apple.security.app-sandbox") is True)
check("it can reach only Vault's app group", len(groups) == 1 and groups[0].endswith(".com.damediaco.vault"), str(groups))
check("the Mac app shares that group", entitlements(bundle).get("com.apple.security.application-groups") == groups)
sig = subprocess.run(["codesign", "-dv", str(appex)], capture_output=True, text=True).stderr
check("signed as com.damediaco.vault.mac.safari", "Identifier=com.damediaco.vault.mac.safari" in sig)
check("signature is valid", subprocess.run(["codesign", "--verify", "--strict", str(appex)]).returncode == 0)

res = appex / "Contents/Resources"
m = json.load(open(res / "manifest.json"))
src = json.load(open(root / "chrome-extension/manifest.json"))
check("same extension version as Chrome", m["version"] == src["version"])
check("Safari manifest: no Chrome key or offscreen page", "key" not in m and "offscreen" not in m["permissions"] and not (res / "offscreen.html").exists())
check("Safari manifest: background page that can empty the clipboard", m["background"].get("scripts") == ["background.js"])
missing = [f for f in ["background.js", "content.js", "popup.html", "menu.html", "savebar.html", "local.js", "common.js", "wordlist.txt"] if not (res / f).exists()]
check("all shared files are there", not missing, ", ".join(missing))
same = all((res / f).read_bytes() == (root / "chrome-extension" / f).read_bytes() for f in ["background.js", "content.js", "local.js"])
check("code is the same as Chrome's", same)

team = groups[0].split(".")[0] if groups else ""
sock = pathlib.Path.home() / f"Library/Group Containers/{team}.com.damediaco.vault/Test/safari.sock"
env = dict(os.environ, VAULT_TEST_MODE="1")
sock.unlink(missing_ok=True)   # a socket left by an earlier run would look ready before the app is listening
p = subprocess.Popen([str(app)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(80):
        if sock.exists():
            break
        time.sleep(.25)
    check("Mac app opens the Safari socket in the app group folder", sock.exists())
    check("only its owner can use it", sock.exists() and oct(sock.stat().st_mode & 0o777) == "0o600")
    reply = b""
    if sock.exists():
        s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(str(sock))
        s.sendall(b'{"cmd":"status","chrome":"1"}\n')
        try:
            while not reply.endswith(b"\n"):
                d = s.recv(4096)
                if not d: break
                reply += d
        except OSError:
            pass
        s.close()
    check("refuses a process that is not the signed Safari extension", b"Only the signed Vault helper" in reply, reply.decode()[:80])
    check("Vault keeps running", p.poll() is None)
finally:
    if p.poll() is None:
        p.terminate(); p.wait(timeout=10)
    subprocess.run([str(app)], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20)

print("\n".join(results))
raise SystemExit(0 if all(r.startswith("PASS") for r in results) else 1)
