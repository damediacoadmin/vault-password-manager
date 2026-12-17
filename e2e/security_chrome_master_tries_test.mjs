// Chrome (iPhone-linked mode): wrong master password tries are limited and counted before the slow
// password check, and a master password change on another device stops the old one working here.
// Drives Chrome's real local.js with synthetic data, a mocked chrome.storage and a mocked server.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { command, lock } from "../chrome-extension/local.js";

const enc = new TextEncoder(), dec = new TextDecoder();
const b64 = (x) => Buffer.from(x).toString("base64");
const raw = new Uint8Array(randomBytes(32));
const salt = new Uint8Array(randomBytes(16));
const master = "synthetic-master";
const hkdf = await crypto.subtle.importKey("raw", raw, "HKDF", false, ["deriveBits"]);
const id = Buffer.from(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0),
  info: enc.encode("vault-sync-id-v1") }, hkdf, 128)).toString("hex");
const pw = await crypto.subtle.importKey("raw", enc.encode(master), "PBKDF2", false, ["deriveBits"]);
const pwKey = await crypto.subtle.importKey("raw", await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt, iterations: 1 }, pw, 256), "AES-GCM", false, ["encrypt"]);
const vaultKey = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
async function seal(data, key, aad) {
  const iv = new Uint8Array(randomBytes(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(aad) }, key, data));
  return b64(Buffer.concat([iv, ct]));
}
const envelope = b64(enc.encode(JSON.stringify({ version: 1, salt: b64(salt), iterations: 1,
  passwordWrap: await seal(raw, pwKey, "pw"), recoveryWrap: "synthetic" })));
const item = { id: "synthetic", kind: "login", title: "Example", username: "user", password: "synthetic-secret", urls: ["https://example.test"] };
const sealedAt = (version, extra = {}) => seal(enc.encode(JSON.stringify({ items: [item], syncRevision: version, ...extra })), vaultKey, "vault-v1");

let local = {}, session = {};
async function fresh() {
  await lock();
  local = { phone: { id, version: 1, sealed: await sealedAt(1), syncPinned: true, envelope, seenAt: Date.now() } };
  session = {};
}
globalThis.chrome = { storage: {
  local: { async get(k) { return { [k]: local[k] }; }, async set(x) { Object.assign(local, x); } },
  session: { async get(keys) { return Object.fromEntries([keys].flat().map((k) => [k, session[k]])); },
    async set(x) { Object.assign(session, x); }, async remove(keys) { for (const k of [keys].flat()) delete session[k]; },
    async setAccessLevel() {} },
} };
let response;
globalThis.fetch = async (url) => {
  assert.match(String(url), /^https:\/\/[^/]+\/vault-sync\/v\//);
  return new Response(JSON.stringify(response), { status: 200, headers: { "content-type": "application/json" } });
};

// Count the slow password checks, and what the stored counter said when each one began.
const realDerive = crypto.subtle.deriveBits.bind(crypto.subtle);
const pbkdf2 = [];
crypto.subtle.deriveBits = async (alg, key, len) => {
  if (alg.name === "PBKDF2") pbkdf2.push(local?.pwFails?.n ?? 0);
  return realDerive(alg, key, len);
};
let now = Date.now();
Date.now = () => now;

// 1. Five free tries, each counted on disk before its password check.
await fresh();
response = { version: 1, payload: local.phone.sealed };
for (let i = 1; i <= 5; i++) {
  const r = await command("unlock", { master: "wrong-" + i });
  assert.equal(r.code, "wrong");
  assert.equal(local.pwFails.n, i);
  assert.equal(pbkdf2.at(-1), i, "the try was counted before the password check ran");
}
// 2. The 6th try right away is refused without any password check.
let checks = pbkdf2.length;
let r = await command("unlock", { master });
assert.equal(r.code, "wait");
assert.match(r.error, /30 seconds/);
assert.equal(pbkdf2.length, checks, "a refused try never runs the password check");
assert.equal(session.lkey, undefined);
// 3. The waits grow: 30 s, 1 min, 5 min, 15 min.
for (const [wait, label] of [[30_000, /1 minute/], [60_000, /5 minutes/], [300_000, /15 minutes/], [900_000, /15 minutes/]]) {
  now += wait - 1000;
  assert.equal((await command("unlock", { master: "wrong" })).code, "wait");
  now += 1000;
  assert.equal((await command("unlock", { master: "wrong" })).code, "wrong");
  r = await command("unlock", { master: "wrong" });
  assert.equal(r.code, "wait"); assert.match(r.error, label);
}
assert.equal(local.pwFails.n, 9);
// 4. The 10th wrong try in a row removes master-password unlock. Even the right password then fails.
now += 900_000;
r = await command("unlock", { master: "wrong" });
assert.equal(r.code, "relink");
assert.equal(JSON.parse(dec.decode(Buffer.from(local.phone.envelope, "base64"))).passwordWrap, undefined);
assert.equal(JSON.parse(dec.decode(Buffer.from(local.phone.envelope, "base64"))).recoveryWrap, "synthetic", "the recovery wrap stays for sync");
now += 900_000;
r = await command("unlock", { master });
assert.equal(r.code, "relink");
assert.match(r.error, /QR code/);
assert.equal(session.lkey, undefined);
console.log("PASS wrong tries: 5 free, then 30 s, 1, 5, 15 min, counted before the check; 10 in a row turns off master unlock");

// 5. The right password resets the count.
await fresh();
response = { version: 1, payload: local.phone.sealed };
for (let i = 0; i < 4; i++) await command("unlock", { master: "wrong" });
assert.equal((await command("unlock", { master })).ok, true);
assert.equal(local.pwFails.n, 0);
console.log("PASS the right master password resets the count");

// 6. A master password change elsewhere: the old password stops working in Chrome.
await lock();
assert.equal(local.phone.masterStamp, null, "a link made before the stamp existed adopts the current state");
response = { version: 2, payload: await sealedAt(2, { masterChanged: 1_900_000_000 }) };
r = await command("unlock", { master });
assert.equal(r.code, "relink");
assert.match(r.error, /changed/);
assert.equal(session.lkey, undefined, "the old master password does not leave Chrome unlocked");
assert.equal(JSON.parse(dec.decode(Buffer.from(local.phone.envelope, "base64"))).passwordWrap, undefined);
r = await command("unlock", { master });
assert.equal(r.code, "relink");
console.log("PASS a master password change elsewhere drops the old master-password unlock");

// 7. A new QR link brings the new wrap and adopts the stamp without dropping it.
await fresh();
local.phone.masterStamp = 1_800_000_000;
local.phone.adoptStamp = true;
response = { version: 2, payload: await sealedAt(2, { masterChanged: 1_900_000_000 }) };
assert.equal((await command("unlock", { master })).ok, true);
assert.equal(local.phone.masterStamp, 1_900_000_000);
assert.ok(JSON.parse(dec.decode(Buffer.from(local.phone.envelope, "base64"))).passwordWrap);
console.log("PASS after a new link the current master password keeps working");
