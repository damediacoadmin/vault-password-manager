// Start the worker with `npx wrangler dev --local --port 8787`, then run this file.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const root = "http://127.0.0.1:8787/vault-sync";
const id = randomBytes(16).toString("hex");
const channel = randomBytes(16).toString("hex");
const stream = (s) => new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(s)); c.close(); } });

const huge = JSON.stringify({ version: 0, payload: "a".repeat(8 * 1024 * 1024), envelope: "x" });
const vault = await fetch(`${root}/v/${id}`, {
  method: "PUT", duplex: "half", headers: { authorization: `Bearer ${"f".repeat(64)}`, "content-type": "application/json" }, body: stream(huge),
});
console.log(`chunked vault PUT: ${vault.status}`);

const padded = JSON.stringify({ pub: "p", box: "b" }) + " ".repeat(4096);
const link = await fetch(`${root}/link/${channel}`, {
  method: "PUT", duplex: "half", headers: { "content-type": "application/json" }, body: stream(padded),
});
console.log(`chunked link PUT: ${link.status}`);

assert.equal(vault.status, 413, "vault body beyond 8 MiB must be refused");
assert.equal(link.status, 413, "link body beyond 4 KiB must be refused");

const token = "a".repeat(64);
const envelope = Buffer.from(JSON.stringify({ version: 1, salt: randomBytes(16).toString("base64"),
  recoveryWrap: randomBytes(60).toString("base64") })).toString("base64");
const small = await fetch(`${root}/v/${randomBytes(16).toString("hex")}`, {
  method: "PUT", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
  body: JSON.stringify({ version: 0, payload: "sealed-test", envelope }),
});
assert.equal(small.status, 200, "an ordinary vault upload still works");
const goodChannel = randomBytes(16).toString("hex");
const handoff = await fetch(`${root}/link/${goodChannel}`, {
  method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ pub: "p", box: "b" }),
});
assert.equal(handoff.status, 200, "an ordinary link write still works");
const firstRead = await fetch(`${root}/link/${goodChannel}`);
const secondRead = await fetch(`${root}/link/${goodChannel}`);
assert.equal(firstRead.status, 200);
assert.equal(secondRead.status, 404);
