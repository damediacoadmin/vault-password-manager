// Rotate only a Debug throwaway vault against the local Worker. Never contacts production.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const worker = "http://127.0.0.1:8787";
const proxy = "http://127.0.0.1:8789";
const run = promisify(execFile);
const phone = async (extra, base = worker) => (await run(app, [], { env: { ...process.env,
  VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${base}/vault-sync/v/`, ...extra }, timeout: 60_000 })).stdout;
const value = (s, label, pattern) => {
  const match = s.match(pattern);
  assert(match, `${label} missing in test app output: ${s}`);
  return match[1];
};
const get = (id, token) => fetch(`${worker}/vault-sync/v/${id}`, { headers: { authorization: `Bearer ${token}` } });
const seed = async () => {
  const out = await phone({ VAULT_TEST_SYNC: "1" });
  return { id: value(out, "ID", /UPLOADED ([a-f0-9]{32})/),
    token: value(out, "token", /TEST_TOKEN ([a-f0-9]{64})/),
    code: value(out, "recovery code", /RECOVERY ([A-Z0-9-]+)/) };
};

assert.equal((await fetch(`${worker}/vault-sync/link/${"0".repeat(32)}`)).status, 404,
  "start npx wrangler dev --local --port 8787 first");
let server, old, mode = "fail", candidate;
try {
  old = await seed();
  const denied = await phone({ VAULT_TEST_ROTATE: "1", VAULT_TEST_MASTER: "wrong-test-master" });
  assert.match(denied, /ERROR wrongPassword/);
  assert.equal((await get(old.id, old.token)).status, 200);
  assert.equal((await fetch(`${worker}/vault-sync/v/${old.id}`, { method: "DELETE",
    headers: { authorization: "Bearer " + "0".repeat(64), "content-type": "application/json" }, body: '{"version":1}' })).status, 401);

  server = http.createServer(async (req, res) => {
    try {
      if (req.method === "DELETE" && req.url === `/vault-sync/v/${old.id}` && mode === "fail") {
        res.writeHead(503); res.end("retry later"); return;
      }
      if (req.method === "DELETE" && req.url === `/vault-sync/v/${old.id}` && mode === "conflict") {
        const current = await (await get(old.id, old.token)).json();
        const envelope = (await (await fetch(`${worker}/vault-sync/v/${old.id}/envelope`)).json()).envelope;
        const write = await fetch(`${worker}/vault-sync/v/${old.id}`, { method: "PUT",
          headers: { authorization: `Bearer ${old.token}`, "content-type": "application/json" },
          body: JSON.stringify({ version: current.version, payload: current.payload, envelope }) });
        assert.equal(write.status, 200, "a second device wrote before retirement");
      }
      if (req.method === "PUT" && req.url?.startsWith("/vault-sync/v/") && req.url !== `/vault-sync/v/${old.id}`) {
        candidate = { id: req.url.slice(-32), token: req.headers.authorization?.slice(7) };
      }
      const chunks = []; for await (const chunk of req) chunks.push(chunk);
      const body = Buffer.concat(chunks);
      const upstream = await fetch(`${worker}${req.url}`, { method: req.method,
        headers: { authorization: req.headers.authorization || "", "content-type": req.headers["content-type"] || "application/json" },
        ...(body.length ? { body } : {}) });
      res.writeHead(upstream.status, { "content-type": upstream.headers.get("content-type") || "application/json" });
      res.end(Buffer.from(await upstream.arrayBuffer()));
    } catch (e) { res.writeHead(502); res.end(String(e)); }
  });
  await new Promise((resolve) => server.listen(8789, "127.0.0.1", resolve));

  const unavailable = await phone({ VAULT_TEST_ROTATE: "1" }, proxy);
  assert.match(unavailable, /ERROR serverUnavailable/);
  assert.equal((await get(old.id, old.token)).status, 200, "old vault must stay active if retirement fails");
  assert.equal((await get(candidate.id, candidate.token)).status, 410, "failed new copy must be retired");

  mode = "conflict";
  const changed = await phone({ VAULT_TEST_ROTATE: "1" }, proxy);
  assert.match(changed, /ERROR changed/);
  assert.equal((await get(old.id, old.token)).status, 200, "concurrent old-device write must block retirement");
  assert.equal((await get(candidate.id, candidate.token)).status, 410, "conflicted new copy must be retired");
  server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); server = null;

  old = await seed();
  const rotated = await phone({ VAULT_TEST_ROTATE: "1" });
  const newID = value(rotated, "new ID", /ROTATED ([a-f0-9]{32})/);
  const newToken = value(rotated, "new token", /TEST_TOKEN ([a-f0-9]{64})/);
  const newCode = value(rotated, "new recovery code", /RECOVERY ([A-Z0-9-]+)/);
  assert.notEqual(newID, old.id);
  assert.notEqual(newCode, old.code);
  assert.equal((await get(old.id, old.token)).status, 410);
  assert.equal((await fetch(`${worker}/vault-sync/v/${old.id}/envelope`)).status, 410);
  assert.equal((await fetch(`${worker}/vault-sync/v/${old.id}`, { method: "PUT",
    headers: { authorization: `Bearer ${old.token}`, "content-type": "application/json" },
    body: JSON.stringify({ version: 0, payload: "anything", envelope: "anything" }) })).status, 410);
  assert.equal((await get(newID, newToken)).status, 200);
  assert.match(await phone({ VAULT_TEST_SYNC_NOW: "1" }), /SYNC Up to date/, "new local vault must unlock after process restart");

  await phone({ VAULT_TEST_CLEANUP: "1" });
  assert.match(await phone({ VAULT_TEST_SYNC_JOIN: newID, VAULT_TEST_RECOVERY: old.code }), /ERROR wrongRecoveryCode/);
  assert.match(await phone({ VAULT_TEST_SYNC_JOIN: newID, VAULT_TEST_RECOVERY: newCode }), new RegExp(`JOINED ${newID}`));
  assert.match(await phone({ VAULT_TEST_PULL: "1" }), /ITEM Example \| dave@example\.com \| harbor-Tangle-7-velvet-Orbit/);

  // A crash after retirement but before the local switch leaves the old local vault recoverable.
  old = await seed(); mode = "capture"; candidate = null;
  server = http.createServer(async (req, res) => {
    try {
      if (req.method === "PUT" && req.url?.startsWith("/vault-sync/v/") && req.url !== `/vault-sync/v/${old.id}`)
        candidate = { id: req.url.slice(-32), token: req.headers.authorization?.slice(7) };
      const chunks = []; for await (const chunk of req) chunks.push(chunk);
      const body = Buffer.concat(chunks);
      const upstream = await fetch(`${worker}${req.url}`, { method: req.method,
        headers: { authorization: req.headers.authorization || "", "content-type": req.headers["content-type"] || "application/json" },
        ...(body.length ? { body } : {}) });
      res.writeHead(upstream.status, { "content-type": upstream.headers.get("content-type") || "application/json" });
      res.end(Buffer.from(await upstream.arrayBuffer()));
    } catch (e) { res.writeHead(502); res.end(String(e)); }
  });
  await new Promise((resolve) => server.listen(8789, "127.0.0.1", resolve));
  await assert.rejects(phone({ VAULT_TEST_ROTATE: "1", VAULT_TEST_CRASH_AFTER_RETIRE: "1" }, proxy),
    (e) => e.code === 89);
  assert.equal((await get(old.id, old.token)).status, 410);
  assert.equal((await get(candidate.id, candidate.token)).status, 200);
  server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); server = null;
  const recovered = await phone({ VAULT_TEST_ROTATE: "1" });
  assert.match(recovered, /ROTATED [a-f0-9]{32}/, "old local vault must survive and rotate after a crash");
  await fetch(`${worker}/vault-sync/v/${candidate.id}`, { method: "DELETE",
    headers: { authorization: `Bearer ${candidate.token}`, "content-type": "application/json" }, body: '{"version":1}' });
  console.log("Rotation rejected wrong master and concurrent writes, retired old copies, preserved logins, and recovered after a crash");
} finally {
  if (server) { server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); }
  await phone({ VAULT_TEST_CLEANUP: "1" });
}
