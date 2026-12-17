#!/usr/bin/env python3
"""Two independent signed MCP helpers against the Debug throwaway test vault.

A "skip the card" grant covers one site and one helper process only. No Chrome runs here, so an
approved fill ends with "Chrome is not connected": reaching that answer without a new approval
means a grant was used, while "The owner said no" means Vault asked again."""
import json
import os
import pathlib
import socket
import subprocess
import time

root = pathlib.Path(__file__).resolve().parent.parent
products = root / "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS"
app, helper = products / "Vault", products / "vault-mcp"
sock = pathlib.Path.home() / "Library/Application Support/Vault/Test/ai.sock"
env = dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="window-once", VAULT_TEST_AI_ENABLED="1")

if sock.exists():
    try:
        probe = socket.socket(socket.AF_UNIX)
        probe.connect(str(sock))
        probe.close()
    except OSError:
        pass
    else:
        raise SystemExit("Another test Vault process owns the socket")

def agent(name):
    p = subprocess.Popen([str(helper)], env=dict(os.environ, VAULT_TEST_MODE="1"),
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def call(method, params):
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n")
        p.stdin.flush()
        return json.loads(p.stdout.readline())
    call("initialize", {"protocolVersion": "2025-06-18", "clientInfo": {"name": name}})
    return p, lambda site="example.test": call("tools/call", {"name": "fill_login", "arguments": {"site": site, "reason": "test"}})["result"]

p = subprocess.Popen([str(app)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(60):
        if sock.exists() and p.poll() is None:
            try:
                s = socket.socket(socket.AF_UNIX)
                s.connect(str(sock))
                s.sendall(b'{"site":"probe.test"}\n')
                s.recv(1024)
                s.close()
                break
            except OSError:
                pass
        time.sleep(.25)
    else:
        raise AssertionError("test Vault did not start")
    assert p.poll() is None, "test Vault exited before the helper connected"
    trusted, trusted_call = agent("Trusted AI")
    impostor, impostor_call = agent("Trusted AI")
    try:
        text = lambda r: r["content"][0]["text"]
        first = trusted_call()
        second = impostor_call()
        third = trusted_call()
        other_site = trusted_call("other.test")
        for name, result in (("first helper", first), ("independent helper with same claimed name", second),
                             ("first helper again", third), ("first helper, other site", other_site)):
            print(name + ":", text(result))
        for result in (first, second, third, other_site):
            assert "quartz" not in text(result) and "harbor" not in text(result) and "Password" not in text(result)
        assert "Chrome" in text(first), "the first approved fill did not reach the Chrome step"
        assert "said no" in text(second), "a new helper reused another process's grant"
        assert "Chrome" in text(third), "the same helper did not get its own grant"
        assert "said no" in text(other_site), "a grant for one site covered another site"
        print("PASS grant is scoped to one helper and one site")
    finally:
        trusted.kill(); impostor.kill()
finally:
    p.terminate()
    p.wait(timeout=10)
    subprocess.run([str(app)], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=20)
