// A local proxy makes the real Debug Swift client see an older valid Worker response.
// No production endpoint or real vault is used.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const worker = "http://127.0.0.1:8787";
const proxyURL = "http://127.0.0.1:8788";
const run = promisify(execFile);
const phone = async (extra, base = worker) => (await run(app, [], { env: { ...process.env,
  VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${base}/vault-sync/v/`, ...extra }, timeout: 60_000 })).stdout;

assert.equal((await fetch(`${worker}/vault-sync/link/${"0".repeat(32)}`)).status, 404,
  "start npx wrangler dev --local --port 8787 first");
let server;
try {
  const seeded = await phone({ VAULT_TEST_SYNC: "1" });
  const id = seeded.match(/UPLOADED ([a-f0-9]{32})/)?.[1];
  const token = seeded.match(/TEST_TOKEN ([a-f0-9]{64})/)?.[1];
  const recovery = seeded.match(/RECOVERY ([A-Z0-9-]+)/)?.[1];
  assert(id && token && recovery);
  const route = `/vault-sync/v/${id}`;
  const headers = { authorization: `Bearer ${token}` };
  const old = await fetch(`${worker}${route}`, { headers }).then((r) => r.json());
  let replayResponse = null;
  server = http.createServer(async (req, res) => {
    try {
      if (replayResponse && req.method === "GET" && req.url === route) {
        res.writeHead(200, { "content-type": "application/json" });
        res.end(JSON.stringify(replayResponse));
        return;
      }
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      const body = Buffer.concat(chunks);
      const upstream = await fetch(`${worker}${req.url}`, { method: req.method,
        headers: { authorization: req.headers.authorization || "", "content-type": req.headers["content-type"] || "application/json" },
        ...(body.length ? { body } : {}) });
      // Node fetch decompresses the body. Do not forward the Worker's original encoding header.
      res.writeHead(upstream.status, { "content-type": upstream.headers.get("content-type") || "application/json" });
      res.end(Buffer.from(await upstream.arrayBuffer()));
    } catch (e) { res.writeHead(502); res.end(String(e)); }
  });
  await new Promise((resolve) => server.listen(8788, "127.0.0.1", resolve));

  assert.match(await phone({ VAULT_TEST_SYNC_NOW: "1" }), /SYNC Up to date/);
  const current = await fetch(`${worker}${route}`, { headers }).then((r) => r.json());
  assert(current.version > old.version);
  replayResponse = old;
  const result = await phone({ VAULT_TEST_SYNC_NOW: "1" }, proxyURL);
  assert.match(result, /SYNC Rollback detected/, "the client must reject an older valid vault response");
  const after = await fetch(`${worker}${route}`, { headers }).then((r) => r.json());
  assert.equal(after.version, current.version, "rollback rejection must not write over the current vault");
  replayResponse = { ...old, version: current.version + 1 };
  const forged = await phone({ VAULT_TEST_SYNC_NOW: "1" }, proxyURL);
  assert.match(forged, /SYNC Rollback detected/, "the client must reject an old ciphertext with a forged higher version");
  const afterForged = await fetch(`${worker}${route}`, { headers }).then((r) => r.json());
  assert.equal(afterForged.version, current.version, "forged version rejection must not write over the current vault");
  await phone({ VAULT_TEST_CLEANUP: "1" });
  replayResponse = old;
  const joined = await phone({ VAULT_TEST_SYNC_JOIN: id, VAULT_TEST_RECOVERY: recovery }, proxyURL);
  assert.match(joined, new RegExp(`JOINED ${id}`));
  assert.match(joined, /LOCAL_REVISION legacy/, "a new device with no trusted checkpoint still accepts a replayed old vault");
  console.log("Existing devices rejected replayed ciphertext; a new device without a trusted checkpoint accepted it");
} finally {
  if (server) { server.closeAllConnections(); await new Promise((resolve) => server.close(resolve)); }
  await phone({ VAULT_TEST_CLEANUP: "1" });
}
