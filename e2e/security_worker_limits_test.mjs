// Start the worker with `npx wrangler dev --local --port 8787`, then run this file.
// Checks the sync server's rate limits. Locally the client IP header is taken as sent, so each part
// uses its own made-up address (in production Cloudflare sets that header itself).
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const root = "http://127.0.0.1:8787/vault-sync";
const hex = (n) => randomBytes(n).toString("hex");
const fakeIP = () => `198.51.100.${1 + Math.floor(Math.random() * 250)}-${hex(3)}`;
const envelope = () => Buffer.from(JSON.stringify({ version: 1, salt: randomBytes(16).toString("base64"),
  recoveryWrap: randomBytes(60).toString("base64") })).toString("base64");
const create = (id, token, ip, payload = "sealed-test") => fetch(`${root}/v/${id}`, {
  method: "PUT", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", "cf-connecting-ip": ip },
  body: JSON.stringify({ version: 0, payload, envelope: envelope() }),
});
let checks = 0;
const ok = (name) => { checks++; console.log(`PASS ${name}`); };

// 1. A flood of envelope reads (and wrong passwords) does not lock out the vault's own devices.
{
  const id = hex(16), token = hex(32), ip = fakeIP();
  assert.equal((await create(id, token, ip)).status, 200);
  const flood = await Promise.all(Array.from({ length: 40 }, () => fetch(`${root}/v/${id}/envelope`).then((r) => r.status)));
  assert.ok(flood.includes(429), "envelope reads are limited");
  const wrong = await Promise.all(Array.from({ length: 10 }, () =>
    fetch(`${root}/v/${id}`, { headers: { authorization: `Bearer ${hex(32)}` } }).then((r) => r.status)));
  assert.ok(wrong.every((s) => s === 429 || s === 401), "wrong passwords get nothing");
  for (let i = 0; i < 5; i++) {
    const r = await fetch(`${root}/v/${id}`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(r.status, 200, "the vault's own device still syncs during the flood");
  }
  const put = await fetch(`${root}/v/${id}`, {
    method: "PUT", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({ version: 1, payload: "sealed-2", envelope: envelope() }),
  });
  assert.equal(put.status, 200, "and can still upload");
  ok("envelope flood does not 429 the authenticated client");
}

// 2. New vaults are limited per client IP: 30 an hour.
{
  const ip = fakeIP();
  for (let i = 0; i < 30; i++) assert.equal((await create(hex(16), hex(32), ip)).status, 200, `vault ${i + 1} of 30`);
  const over = await create(hex(16), hex(32), ip);
  assert.equal(over.status, 429, "the 31st new vault from one IP within an hour is refused");
  assert.equal((await create(hex(16), hex(32), fakeIP())).status, 200, "another IP is not affected");
  ok("vault creation limited per IP");
}

// 3. Existing vaults keep working for that IP after its creation budget is used.
{
  const ip = fakeIP(), id = hex(16), token = hex(32);
  assert.equal((await create(id, token, ip)).status, 200);
  for (let i = 0; i < 30; i++) await create(hex(16), hex(32), ip);
  const r = await fetch(`${root}/v/${id}`, { headers: { authorization: `Bearer ${token}`, "cf-connecting-ip": ip } });
  assert.equal(r.status, 200, "syncing an existing vault is not a creation");
  ok("existing vault unaffected by the creation limit");
}

// 4. New link channels are limited per client IP: 60 an hour.
{
  const ip = fakeIP();
  const write = () => fetch(`${root}/link/${hex(16)}`, {
    method: "PUT", headers: { "content-type": "application/json", "cf-connecting-ip": ip }, body: JSON.stringify({ pub: "p", box: "b" }),
  }).then((r) => r.status);
  for (let i = 0; i < 60; i++) assert.equal(await write(), 200, `link ${i + 1} of 60`);
  assert.equal(await write(), 429, "the 61st link channel from one IP within an hour is refused");
  ok("link channel creation limited per IP");
}

// 5. A vault just under the 6 MiB body cap still uploads.
{
  const r = await create(hex(16), hex(32), fakeIP(), "a".repeat(5 * 1024 * 1024));
  assert.equal(r.status, 200, "a 5 MiB vault is accepted");
  ok("5 MiB vault accepted");
}

console.log(`${checks}/5 checks passed`);
