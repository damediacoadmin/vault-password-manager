// Chrome (iPhone-linked mode): 2FA codes only for the page's own site (or an explicit popup pick),
// and copying from the popup on a new tab or a non-https page asks for the master password first.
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
const item = { id: "synthetic", kind: "login", title: "Example", username: "user", password: "synthetic-secret", urls: ["https://example.test"], otp: "JBSWY3DPEHPK3PXP" };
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

await fresh();
response = { version: 1, payload: local.phone.sealed };
assert.equal((await command("unlock", { master })).ok, true);

let r = await command("code", { id: item.id, url: "https://example.test/login" });
assert.equal(r.ok, true, "own site gets its code");
r = await command("code", { id: item.id, url: "https://evil.test/login" });
assert.equal(r.ok, false); assert.equal(r.code, "denied");
assert.match(r.error, /another site/);
r = await command("code", { id: item.id });
assert.equal(r.ok, false, "no page address: no code");
r = await command("code", { id: item.id, active: true });
assert.equal(r.ok, true, "picked in the popup");
console.log("PASS 2FA codes only for the page's own site or an explicit popup pick");

for (const url of ["", "chrome://newtab/", "http://example.test/login", "https://evil.test/"]) {
  r = await command("fill", { id: item.id, url, purpose: "copy" });
  assert.equal(r.code, "confirm", `copy on ${url || "a new tab"} asks for the master password`);
  r = await command("fill", { id: item.id, url, purpose: "copy", master });
  assert.equal(r.password, item.password, `copy on ${url || "a new tab"} works after the master password`);
}
r = await command("fill", { id: item.id, url: "https://example.test/", purpose: "copy" });
assert.equal(r.password, item.password, "copy on the login's own https site needs nothing more");
r = await command("fill", { id: item.id, url: "http://example.test/login" });
assert.equal(r.ok, false); assert.match(r.error, /secure/);
r = await command("fill", { id: item.id, url: "http://example.test/login", master });
assert.equal(r.ok, false, "filling into a non-https page is refused even with the master password");
console.log("PASS popup copy on a new tab or non-https page asks for the master password; fill stays https only");
