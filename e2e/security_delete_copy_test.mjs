// Delete the synced copy of a Debug throwaway vault on the local Worker. Never contacts production.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const worker = "http://127.0.0.1:8787";
const run = promisify(execFile);
const mac = async (extra) => (await run(app, [], { env: { ...process.env,
  VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${worker}/vault-sync/v/`, ...extra }, timeout: 60_000 })).stdout;
const value = (s, label, pattern) => {
  const match = s.match(pattern);
  assert(match, `${label} missing in test app output: ${s}`);
  return match[1];
};
const get = (id, token) => fetch(`${worker}/vault-sync/v/${id}`, { headers: { authorization: `Bearer ${token}` } });

assert.equal((await fetch(`${worker}/vault-sync/link/${"0".repeat(32)}`)).status, 404,
  "start npx wrangler dev --local --port 8787 first");
let passed = 0;
const check = (ok, label) => { assert(ok, label); passed++; console.log(`ok ${passed} ${label}`); };
try {
  const seeded = await mac({ VAULT_TEST_SYNC: "1" });
  const id = value(seeded, "ID", /UPLOADED ([a-f0-9]{32})/);
  const token = value(seeded, "token", /TEST_TOKEN ([a-f0-9]{64})/);
  check((await get(id, token)).status === 200, "server holds the test vault before delete");

  const out = await mac({ VAULT_TEST_DELETE_REMOTE: "1" });
  check(!/ERROR/.test(out), `delete runs without error (${out.trim()})`);
  check(out.includes(`DELETED ${id}`), "deleted the right vault id");
  check(/sync=false/.test(out), "sync is off on this device afterwards");
  check(/items=4/.test(out), "items stay on this device");
  check((await get(id, token)).status === 410, "server copy is gone (retired)");
  check((await fetch(`${worker}/vault-sync/v/${id}/envelope`)).status === 410, "recovery envelope is gone too");

  const put = await fetch(`${worker}/vault-sync/v/${id}`, { method: "PUT",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({ version: 0, payload: "AA==", envelope: "AA==" }) });
  check(put.status === 410, "an old device cannot bring the deleted copy back");

  const again = await mac({ VAULT_TEST_DELETE_REMOTE: "1" });
  check(again.includes(`DELETED ${id}`) && !/ERROR/.test(again), "deleting again is harmless");
  console.log(`${passed}/${passed} delete-synced-copy checks passed`);
} finally {
  await mac({ VAULT_TEST_CLEANUP: "1" }).catch(() => {});
}
