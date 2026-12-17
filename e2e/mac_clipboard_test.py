#!/usr/bin/env python3
"""Mac clipboard: a copied secret is marked concealed and cleared after the set time, also when the
process that copied it (like the AutoFill extension) has already quit, because the Vault app clears
it. Uses a private test clipboard (Debug build, VAULT_TEST_MODE=1), never the real one."""
import os, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault")
SOCK = os.path.expanduser("~/Library/Application Support/Vault/Test/ai.sock")
env = dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLIP_SECONDS="2")
results = []
def check(name, ok, extra=""): results.append(("PASS" if ok else "FAIL") + "  " + name + (f"  ({extra})" if extra else ""))
def clip(action):
    out = subprocess.run([APP], env=dict(env, VAULT_TEST_CLIPBOARD=action), capture_output=True, text=True, timeout=30).stdout
    return out.strip().splitlines()[-1] if out.strip() else ""

try: os.unlink(SOCK)
except FileNotFoundError: pass
app = subprocess.Popen([APP], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(60):
    if os.path.exists(SOCK): break
    time.sleep(0.25)
time.sleep(0.5)
try:
    clip("copy")
    r = clip("read")
    check("copied secret is on the clipboard, marked concealed", r == "CLIP synthetic-clip-secret concealed=true", r)
    time.sleep(3.5)
    r = clip("read")
    check("the Vault app clears it after the copier quit", r.startswith("CLIP EMPTY"), r)
    clip("copy"); clip("other")
    time.sleep(3.5)
    r = clip("read")
    check("something you copied afterwards is left alone", r == "CLIP synthetic-user-copy concealed=false", r)
finally:
    app.terminate(); app.wait(timeout=10)
    clip("release")
    subprocess.run([APP], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"), timeout=30)
print("\n".join(results))
sys.exit(0 if all(r.startswith("PASS") for r in results) else 1)
