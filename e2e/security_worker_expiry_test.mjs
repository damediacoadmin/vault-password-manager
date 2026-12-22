// Unused vaults expire. Start the worker with a short "unused" time:
// `npx wrangler dev --local --port 8787 --var TEST_UNUSED_MS:8000`, then run this file.
// In production the time is 400 days; this checks the same code with 8 seconds.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const root = "http://127.0.0.1:8787/vault-sync";
const auth = (t) => ({ authorization: `Bearer ${t}`, "content-type": "application/json" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const envelope = () => Buffer.from(JSON.stringify({ version: 1, salt: randomBytes(16).toString("base64"),
  recoveryWrap: randomBytes(60).toString("base64") })).toString("base64");

async function vault() {
  const id = randomBytes(16).toString("hex"), token = randomBytes(32).toString("hex");
  const r = await fetch(`${root}/v/${id}`, { method: "PUT", headers: auth(token), body: JSON.stringify({ version: 0, payload: "sealed", envelope: envelope() }) });
  assert.equal(r.status, 200);
  const c = randomBytes(16).toString("hex");
  assert.equal((await fetch(`${root}/v/${id}/blob/${c}`, { method: "PUT", headers: auth(token), body: JSON.stringify({ data: randomBytes(100).toString("base64") }) })).status, 200);
  return { id, token, c };
}

const idle = await vault();
const busy = await vault();
// The busy vault is read about every second for 20 seconds; the idle one is left alone.
const start = Date.now();
while (Date.now() - start < 20_000) {
  await sleep(1000);
  const st = (await fetch(`${root}/v/${busy.id}`, { headers: auth(busy.token) })).status;
  assert.equal(st, 200, "a vault in use stays");
}
assert.equal((await fetch(`${root}/v/${idle.id}`, { headers: auth(idle.token) })).status, 404, "an unused vault is deleted");
assert.equal((await fetch(`${root}/v/${idle.id}/envelope`)).status, 404, "with its recovery wrap");
// Its id is free again: a device that comes back simply uploads its copy.
const back = await fetch(`${root}/v/${idle.id}`, { method: "PUT", headers: auth(idle.token), body: JSON.stringify({ version: 0, payload: "sealed", envelope: envelope() }) });
assert.equal(back.status, 200, "a returning device can upload again");
const chunks = await (await fetch(`${root}/v/${idle.id}/blobs`, { headers: auth(idle.token) })).json();
assert.equal(chunks.blobs.length, 0, "the old attachments went with it");
console.log("worker expiry: ok");
