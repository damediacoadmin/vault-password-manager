#!/usr/bin/env python3
"""End-to-end test of the AI agent connection (vault-mcp -> Vault Mac app), using a throwaway
test vault (Debug build, VAULT_TEST_MODE=1). Never touches the real vault.

Run from the repo root after a Debug build of the VaultMac scheme into build/dd."""
import json, os, socket, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROD = os.path.join(ROOT, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS")
APP, MCP = os.path.join(PROD, "Vault"), os.path.join(PROD, "vault-mcp")
SOCK = os.path.expanduser("~/Library/Application Support/Vault/Test/ai.sock")
results = []

def check(name, ok, extra=""):
    results.append(("PASS" if ok else "FAIL") + "  " + name + (f"  ({extra})" if extra else ""))

def start_app(**env):
    try: os.unlink(SOCK)
    except FileNotFoundError: pass
    e = dict(os.environ, VAULT_TEST_MODE="1", **env)
    p = subprocess.Popen([APP], env=e, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(60):
        if os.path.exists(SOCK): break
        time.sleep(0.25)
    time.sleep(0.5)
    return p

class Agent:
    """Talks MCP (JSON-RPC over stdio) to vault-mcp, like Claude Code does."""
    def __init__(self, client="claude-code"):
        self.p = subprocess.Popen([MCP], env=dict(os.environ, VAULT_TEST_MODE="1"), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.n = 0
        self.init = self.call("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": client, "version": "1"}})
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}) + "\n"); self.p.stdin.flush()
    def call(self, method, params=None):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}}) + "\n"); self.p.stdin.flush()
        return json.loads(self.p.stdout.readline())
    def tool(self, name, site, reason="Test sign-in"):
        r = self.call("tools/call", {"name": name, "arguments": {"site": site, "reason": reason}})["result"]
        return r["isError"], r["content"][0]["text"]
    def login(self, site, reason="Test sign-in"): return self.tool("get_login", site, reason)
    def fill(self, site, reason="Test sign-in"): return self.tool("fill_login", site, reason)
    def close(self): self.p.kill()

SECRETS = ["harbor-Tangle-7-velvet-Orbit", "quartz-Ember-3-saddle-river", "never-Share-This-9", "Password:", "One-time code"]
def no_secret(text): return not any(s in text for s in SECRETS)

def restart(**env):
    global app
    app.kill(); app.wait()
    app = start_app(**env)

# 0. A fresh vault refuses AI until the owner turns it on
app = start_app(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="once")
a = Agent()
err, text = a.fill("example.test")
check("fresh vault: fill_login refused until turned on", err and "turned off" in text and no_secret(text), text)
err, text = a.login("example.test")
check("fresh vault: get_login refused until turned on", err and "turned off" in text and no_secret(text), text)
a.close()

# 1. Turned on, fill mode (the default): the AI never gets the password
restart(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="once", VAULT_TEST_AI_ENABLED="1")
a = Agent()
check("agent connects (MCP initialize)", a.init.get("result", {}).get("serverInfo", {}).get("name") == "vault")
tools = a.call("tools/list")["result"]["tools"]
check("two tools: fill_login and get_login, no list or export", [t["name"] for t in tools] == ["fill_login", "get_login"])
err, text = a.login("https://login.example.test/signin")
check("reading passwords as text is off by default", err and "turned off" in text and "fill_login" in text and no_secret(text), text)
err, text = a.fill("https://login.example.test/signin")
check("approved fill without Chrome says so, shares nothing", err and "Chrome" in text and no_secret(text), text)
a.close()

# 2. Reading as text turned on separately
restart(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="once", VAULT_TEST_AI_ENABLED="1", VAULT_TEST_AI_REVEAL="1")
a = Agent()
err, text = a.login("https://login.example.test/signin")
check("approved read returns the login", not err and "Password: harbor-Tangle-7-velvet-Orbit" in text and "One-time code" in text)
err, text = a.login("nowhere.test")
check("unknown site gives a clear 'no login' answer", err and "No login saved" in text, text)
err, text = a.login("bank.test")
check("login marked 'never share with AI' is refused", err and "never be shared" in text and no_secret(text), text)
err, text = a.fill("bank.test")
check("'never share with AI' also blocks fill", err and "never be shared" in text, text)
err, text = a.login("not a site")
check("garbage site name rejected", err, text)
a.close()

# 3. Owner says no
restart(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="deny", VAULT_TEST_AI_ENABLED="1", VAULT_TEST_AI_REVEAL="1")
a = Agent()
err, text = a.login("example.test")
check("owner says no -> nothing shared", err and "said no" in text and no_secret(text), text)
a.close()

# 4. Touch ID fails
restart(VAULT_TEST_APPROVE="0", VAULT_TEST_AI_ANSWER="once", VAULT_TEST_AI_ENABLED="1", VAULT_TEST_AI_REVEAL="1")
a = Agent()
err, text = a.login("example.test")
check("Touch ID not confirmed -> nothing shared", err and "Touch ID" in text and no_secret(text), text)
a.close()

# 5. No time window for reading as text: the second read asks again
restart(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="window-once", VAULT_TEST_AI_ENABLED="1", VAULT_TEST_AI_REVEAL="1")
a = Agent()
first, second = a.login("example.test"), a.login("example.test")
check("a time window never covers reading as text", not first[0] and second[0] and "said no" in second[1], second[1])
a.close()

# 6. The hourly cap
restart(VAULT_TEST_APPROVE="1", VAULT_TEST_AI_ANSWER="once", VAULT_TEST_AI_ENABLED="1", VAULT_TEST_AI_REVEAL="1")
a = Agent()
oks = [a.login("example.test")[0] is False for _ in range(10)]
check("10 approved requests in an hour work", all(oks), f"{sum(oks)}/10")
err, text = a.login("example.test")
check("11th request in an hour pauses AI access", err and "Too many requests" in text, text)
err, text = a.fill("other.test")
check("access stays off after the pause", err and "turned off" in text, text)
a.close()

# 5. Only the signed helper may connect to the socket
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(SOCK); s.sendall(b'{"site":"example.test","reason":"x"}\n')
reply = s.recv(4096).decode(); s.close()
check("unsigned process talking to the socket is refused", "Only the signed Vault helper" in reply and "Password" not in reply)
check("socket is private to this user (0600)", oct(os.stat(SOCK).st_mode & 0o777) == "0o600")
app.kill(); app.wait()

subprocess.run([APP], env=dict(os.environ, VAULT_TEST_MODE="1", VAULT_TEST_CLEANUP="1"))
print("\n".join(results))
sys.exit(0 if all(r.startswith("PASS") for r in results) else 1)
