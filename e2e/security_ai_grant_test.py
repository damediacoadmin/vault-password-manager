#!/usr/bin/env python3
"""Two independent signed MCP helpers against the Debug throwaway test vault."""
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
env = dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="window-once")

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
    return p, lambda: call("tools/call", {"name": "get_login", "arguments": {"site": "example.test", "reason": "test"}})["result"]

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
        first = trusted_call()
        second = impostor_call()
        third = trusted_call()
        print("first helper:", "shared" if not first["isError"] else "denied")
        print("independent helper with same claimed name:", "shared" if not second["isError"] else "denied")
        print("first helper again:", "shared" if not third["isError"] else "denied")
        for result in (first, second, third):
            if result["isError"]:
                print("denial:", result["content"][0]["text"])
        assert not first["isError"]
        assert second["isError"], "a new helper reused another process's 15-minute grant"
        assert not third["isError"]
    finally:
        trusted.kill(); impostor.kill()
finally:
    p.terminate()
    p.wait(timeout=10)
    subprocess.run([str(app)], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=20)
