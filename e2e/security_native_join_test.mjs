// Local Worker and Debug test vault only: join uses the saved recovery code,
// then the chosen local master password opens the restored vault.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const sync = "http://127.0.0.1:8787/vault-sync/";
const phone = (extra) => execFileSync(app, [], { env: { ...process.env, VAULT_TEST_MODE: "1",
  VAULT_TEST_SYNC_URL: `${sync}v/`, ...extra }, timeout: 60_000 }).toString();

assert.equal((await fetch(`${sync}link/${"0".repeat(32)}`)).status, 404,
  "start npx wrangler dev --local --port 8787 first");
try {
  const uploaded = phone({ VAULT_TEST_SYNC: "1" });
  const id = uploaded.match(/UPLOADED ([a-f0-9]{32})/)?.[1];
  const recovery = uploaded.match(/RECOVERY ([A-Z2-9-]+)/)?.[1];
  assert(id && recovery, `Debug seed did not provide test join inputs: ${uploaded}`);
  phone({ VAULT_TEST_CLEANUP: "1" });
  assert.match(phone({ VAULT_TEST_SYNC_JOIN: id, VAULT_TEST_RECOVERY: "WRONG-CODE" }), /ERROR/);
  assert.match(phone({ VAULT_TEST_SYNC_JOIN: id, VAULT_TEST_RECOVERY: recovery }), new RegExp(`JOINED ${id}`));
  const opened = phone({ VAULT_TEST_PULL: "1" });
  assert.match(opened, /ITEM Example \| dave@example\.com \| harbor-Tangle-7-velvet-Orbit/);
  console.log("Native join rejected a wrong recovery code and restored the synthetic vault with its local master password");
} finally {
  phone({ VAULT_TEST_CLEANUP: "1" });
}
