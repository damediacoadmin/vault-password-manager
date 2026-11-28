// Drive Chrome's actual local sync code with synthetic ciphertext and a mocked server.
// fetch is replaced before any command, so this test cannot contact production.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { command, lock } from "../chrome-extension/local.js";

const enc = new TextEncoder();
const b64 = (x) => Buffer.from(x).toString("base64");
const raw = new Uint8Array(randomBytes(32));
const salt = new Uint8Array(randomBytes(16));
const master = "synthetic-master";
const hkdf = await crypto.subtle.importKey("raw", raw, "HKDF", false, ["deriveBits"]);
const id = Buffer.from(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0),
  info: enc.encode("vault-sync-id-v1") }, hkdf, 128)).toString("hex");
const pw = await crypto.subtle.importKey("raw", enc.encode(master), "PBKDF2", false, ["deriveBits"]);
const pwRaw = await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt, iterations: 1 }, pw, 256);
const pwKey = await crypto.subtle.importKey("raw", pwRaw, "AES-GCM", false, ["encrypt"]);
const vaultKey = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
async function seal(data, key, aad) {
  const iv = new Uint8Array(randomBytes(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(aad) }, key, data));
  return b64(Buffer.concat([iv, ct]));
}
const envelope = b64(enc.encode(JSON.stringify({ version: 1, salt: b64(salt), iterations: 1,
  passwordWrap: await seal(raw, pwKey, "pw"), recoveryWrap: "synthetic" })));
const item = { id: "synthetic", kind: "login", title: "Example", username: "user", password: "latest-synthetic-secret",
  urls: ["https://example.test"] };
const current = await seal(enc.encode(JSON.stringify({ items: [item], syncRevision: 2 })), vaultKey, "vault-v1");
const old = await seal(enc.encode(JSON.stringify({ items: [{ ...item, password: "old-synthetic-secret" }], syncRevision: 1 })), vaultKey, "vault-v1");
const local = { phone: { id, version: 2, sealed: current, syncPinned: true, envelope, seenAt: Date.now() } };
const session = {};
globalThis.chrome = { storage: {
  local: { async get(k) { return { [k]: local[k] }; }, async set(x) { Object.assign(local, x); } },
  session: { async get(keys) { return Object.fromEntries(keys.map((k) => [k, session[k]])); },
    async set(x) { Object.assign(session, x); }, async remove(keys) { for (const k of keys) delete session[k]; },
    async setAccessLevel() {} },
} };
let response = { version: 1, payload: old };
let responseStatus = 200;
globalThis.fetch = async (url) => {
  assert.match(String(url), /^https:\/\/[^/]+\/vault-sync\/v\//);
  return new Response(JSON.stringify(response), { status: responseStatus, headers: { "content-type": "application/json" } });
};

let r = await command("unlock", { master });
assert.match(r.error, /rollback/i);
assert.equal(local.phone.version, 2);
assert.equal(local.phone.sealed, current);
await lock();
response = { version: 3, payload: old };
r = await command("unlock", { master });
assert.match(r.error, /rollback/i, "forged higher version cannot make old ciphertext current");
assert.equal(local.phone.version, 2);
await lock();
response = { version: 2, payload: current };
r = await command("unlock", { master });
assert.equal(r.ok, true);
assert.equal((await command("fill", { id: item.id, url: "https://example.test" })).password, item.password);
await lock();
responseStatus = 410;
r = await command("unlock", { master });
assert.equal(r.code, "relink", "retired Chrome links must require a new phone link");
assert.equal(session.lkey, undefined, "retired links must not keep the old key unlocked");
console.log("Chrome kept the current synthetic vault when the server replayed older ciphertext");
