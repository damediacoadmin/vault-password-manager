// Sealed file chunks on the sync worker. Start the worker with
// `npx wrangler dev --local --port 8787`, then run this file.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const root = "http://127.0.0.1:8787/vault-sync";
const id = randomBytes(16).toString("hex");
const token = randomBytes(32).toString("hex");
const auth = (t) => ({ authorization: `Bearer ${t}`, "content-type": "application/json" });
const blob = (c) => `${root}/v/${id}/blob/${c}`;
const chunk = () => randomBytes(16).toString("hex");
const sealed = (n) => randomBytes(n).toString("base64");
const stream = (s) => new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(s)); c.close(); } });

// No vault yet: nothing can be stored.
const early = await fetch(blob(chunk()), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: sealed(64) }) });
assert.equal(early.status, 404, "chunks need an existing vault");

const envelope = Buffer.from(JSON.stringify({ version: 1, salt: randomBytes(16).toString("base64"),
  recoveryWrap: randomBytes(60).toString("base64") })).toString("base64");
const made = await fetch(`${root}/v/${id}`, { method: "PUT", headers: auth(token), body: JSON.stringify({ version: 0, payload: "sealed", envelope }) });
assert.equal(made.status, 200);

const c1 = chunk();
assert.equal((await fetch(blob(c1), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: sealed(1000) }) })).status, 200);
assert.equal((await fetch(blob(c1), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: sealed(1000) }) })).status, 409,
  "a chunk is written once and never replaced");

// Wrong or missing password: no read, write, list or delete.
const wrong = randomBytes(32).toString("hex");
assert.equal((await fetch(blob(c1), { headers: auth(wrong) })).status, 401);
assert.equal((await fetch(blob(c1))).status, 401);
assert.equal((await fetch(blob(chunk()), { method: "PUT", headers: auth(wrong), body: JSON.stringify({ data: sealed(64) }) })).status, 401);
assert.equal((await fetch(`${root}/v/${id}/blobs`, { headers: auth(wrong) })).status, 401);
assert.equal((await fetch(blob(c1), { method: "DELETE", headers: auth(wrong) })).status, 401);

// Only sealed-looking base64 is accepted, and ids must be 32 hex characters.
assert.equal((await fetch(blob(chunk()), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: "not base64!" }) })).status, 400);
assert.equal((await fetch(blob(chunk()), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: "QUJD" }) })).status, 400);
assert.equal((await fetch(`${root}/v/${id}/blob/../../x`, { headers: auth(token) })).status, 404);
assert.equal((await fetch(`${root}/v/${id}/blob/ABCDEF0123456789ABCDEF0123456789`, { headers: auth(token) })).status, 404);

// Size: one chunk is at most 1.5 MiB of text, even when streamed without a length.
const big = JSON.stringify({ data: "A".repeat(1_600_000) });
const tooBig = await fetch(blob(chunk()), { method: "PUT", duplex: "half", headers: auth(token), body: stream(big) });
assert.equal(tooBig.status, 413);
const fullSize = await fetch(blob(chunk()), { method: "PUT", headers: auth(token), body: JSON.stringify({ data: sealed(1_000_028) }) });
assert.equal(fullSize.status, 200, "a full 1 MB sealed chunk fits");

// Read back, list, delete.
const got = await (await fetch(blob(c1), { headers: auth(token) })).json();
assert.equal(Buffer.from(got.data, "base64").length, 1000);
const list = await (await fetch(`${root}/v/${id}/blobs`, { headers: auth(token) })).json();
assert.equal(list.blobs.length, 2);
assert.ok(list.blobs.every((b) => typeof b.created === "number" && typeof b.size === "number"));
assert.equal(list.quota, 250 * 1024 * 1024);
assert.equal((await fetch(blob(c1), { method: "DELETE", headers: auth(token) })).status, 200);
assert.equal((await fetch(blob(c1), { headers: auth(token) })).status, 404);

// Retiring the vault deletes its chunks.
const v = (await (await fetch(`${root}/v/${id}`, { headers: auth(token) })).json()).version;
assert.equal((await fetch(`${root}/v/${id}`, { method: "DELETE", headers: auth(token), body: JSON.stringify({ version: v }) })).status, 200);
assert.equal((await fetch(`${root}/v/${id}/blobs`, { headers: auth(token) })).status, 410);
console.log("worker files: ok");
