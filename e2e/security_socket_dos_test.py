#!/usr/bin/env python3
"""An unsigned local process disconnects from the Debug test socket before denial is written."""
import os
import pathlib
import socket
import subprocess
import time

root = pathlib.Path(__file__).resolve().parent.parent
app = root / "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault"
sock = pathlib.Path.home() / "Library/Application Support/Vault/Test/ai.sock"
if sock.exists():
    try:
        s = socket.socket(socket.AF_UNIX); s.connect(str(sock))
        s.sendall(b'{"site":"probe.test"}\n'); s.recv(1024); s.close()
    except OSError:
        pass
    else:
        raise SystemExit("Another test Vault process owns the socket")

env = dict(os.environ, VAULT_TEST_MODE="1")
p = subprocess.Popen([str(app)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(60):
        if sock.exists() and p.poll() is None:
            try:
                s = socket.socket(socket.AF_UNIX); s.connect(str(sock))
                s.sendall(b'{"site":"probe.test"}\n'); s.recv(1024); s.close()
                break
            except OSError:
                pass
        time.sleep(.25)
    else:
        raise AssertionError("test Vault did not start")
    for _ in range(10):
        s = socket.socket(socket.AF_UNIX); s.connect(str(sock)); s.close()
        time.sleep(.1)
        if p.poll() is not None:
            break
    print("test Vault exit code after disconnects:", p.poll())
    assert p.poll() is None, "unsigned socket clients can crash Vault"
finally:
    if p.poll() is None:
        p.terminate(); p.wait(timeout=10)
    subprocess.run([str(app)], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"),
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True, timeout=20)
