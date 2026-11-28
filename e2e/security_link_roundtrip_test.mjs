// Local Worker plus Debug test vault: the real Swift sender and Chrome receiver agree on
// the confirmation code. No production sync address or real vault is used.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const sync = "http://127.0.0.1:8787/vault-sync/";
const source = await fs.readFile(new URL("../chrome-extension/local.js", import.meta.url), "utf8");
assert.match(source, /const SYNC = "[^"]+";/);
const Local = await import(`data:text/javascript;base64,${Buffer.from(source.replace(
  /const SYNC = "[^"]+";/, `const SYNC = "${sync}";`)).toString("base64")}`);
const disk = {}, session = {};
const get = (state, keys) => Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((key) => [key, state[key]]));
const remove = (state, keys) => { for (const key of Array.isArray(keys) ? keys : [keys]) delete state[key]; };
globalThis.chrome = { storage: {
  local: { get: async (keys) => get(disk, keys), set: async (x) => Object.assign(disk, x),
    remove: async (keys) => remove(disk, keys) },
  session: { get: async (keys) => get(session, keys), set: async (x) => Object.assign(session, x),
    remove: async (keys) => remove(session, keys), setAccessLevel: async () => {} },
} };
const phone = (extra) => execFileSync(app, [], { env: { ...process.env, VAULT_TEST_MODE: "1",
  VAULT_TEST_SYNC_URL: `${sync}v/`, ...extra }, timeout: 60_000 }).toString();

const health = await fetch(`${sync}link/${"0".repeat(32)}`).catch(() => null);
assert.equal(health?.status, 404, "start npx wrangler dev --local --port 8787 first");
try {
  assert.match(phone({ VAULT_TEST_SYNC: "1" }), /UPLOADED [a-f0-9]{32}/);
  const request = await Local.linkStart();
  const sent = phone({ VAULT_TEST_LINK: request.text });
  const code = sent.match(/LINKED ([0-9]{8})/)?.[1];
  assert(code, `Swift sender did not return a confirmation code: ${sent}`);
  assert.equal((await Local.linkPoll()).code, "confirm");
  assert.equal(session.pendingLink.code, code, "Swift and Chrome must derive the same code");
  assert.equal(disk.phone, undefined, "Chrome must remain unlinked before confirmation");
  assert.equal((await Local.linkConfirm(code)).ok, true);
  assert.equal(session.pendingLink, undefined);
  assert.equal(typeof disk.phone.envelope, "string", "the encrypted handoff must include the local password wrap");
  const list = await Local.command("logins", { url: "https://login.example.test" });
  assert.equal(list.ok, true);
  assert.equal(list.logins.length, 2);
  const published = await fetch(`${sync}v/${disk.phone.id}/envelope`);
  const recoveryOnly = JSON.parse(Buffer.from((await published.json()).envelope, "base64").toString());
  assert.equal(recoveryOnly.passwordWrap, undefined);
  assert.equal((await Local.command("lock", {})).state, "locked");
  assert.equal((await Local.command("unlock", { master: "test-only-not-real-0" })).state, "unlocked");
  disk.phone.envelope = Buffer.from(JSON.stringify(recoveryOnly)).toString("base64");
  await Local.command("lock", {});
  assert.equal((await Local.command("unlock", { master: "test-only-not-real-0" })).code, "relink");
  console.log("Phone code confirmed the local handoff; Chrome later unlocked with its local password wrap, absent from sync");
} finally {
  phone({ VAULT_TEST_CLEANUP: "1" });
}
