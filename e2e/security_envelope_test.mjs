// Local-only regression: a leaked sync code must not expose a master-password verifier.
// Start `npx wrangler dev --local --port 8787` first. No real vault or remote host is used.
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const enc = new TextEncoder(), dec = new TextDecoder();
const b64 = (b) => Buffer.from(b).toString("base64");
const from64 = (s) => new Uint8Array(Buffer.from(s, "base64"));
const raw = new Uint8Array(randomBytes(32));
const salt = new Uint8Array(randomBytes(16));
const master = "test-only-weak-master";

async function hkdf(key, label, count, hkdfSalt = new Uint8Array(0)) {
  const k = await crypto.subtle.importKey("raw", key, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256",
    salt: hkdfSalt, info: enc.encode(label) }, k, count * 8));
}
async function aes(rawKey, data, aad, decrypt = false) {
  const k = await crypto.subtle.importKey("raw", rawKey, "AES-GCM", false, [decrypt ? "decrypt" : "encrypt"]);
  if (decrypt) return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: data.subarray(0, 12),
    additionalData: enc.encode(aad) }, k, data.subarray(12)));
  const iv = new Uint8Array(randomBytes(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(aad) }, k, data));
  const out = new Uint8Array(iv.length + ct.length); out.set(iv); out.set(ct, iv.length); return out;
}
async function passwordKey(candidate) {
  const k = await crypto.subtle.importKey("raw", enc.encode(candidate.normalize("NFC")), "PBKDF2", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256",
    salt, iterations: 650_000 }, k, 256));
}

const id = Buffer.from(await hkdf(raw, "vault-sync-id-v1", 16)).toString("hex");
const token = Buffer.from(await hkdf(raw, "vault-sync-auth-v1", 32)).toString("hex");
const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const recoveryCode = [...randomBytes(30)].map((b) => alphabet[b % alphabet.length]).join("");
const recoveryKey = await hkdf(enc.encode(recoveryCode), "vault-recovery-v1", 32, salt);
const env = { version: 1, salt: b64(salt), iterations: 650_000,
  passwordWrap: b64(await aes(await passwordKey(master), raw, "pw")),
  recoveryWrap: b64(await aes(recoveryKey, raw, "rc")) };
const sealed = b64(await aes(raw, enc.encode(JSON.stringify({ items: [{ password: "synthetic-secret" }] })), "vault-v1"));
const url = `http://127.0.0.1:8787/vault-sync/v/${id}`;
const upload = await fetch(url, { method: "PUT", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
  body: JSON.stringify({ version: 0, payload: sealed, envelope: b64(enc.encode(JSON.stringify(env))) }) });
assert.equal(upload.status, 200);

// The attacker only has the displayed sync code (id), not the bearer token.
const exposed = await fetch(`${url}/envelope`);
assert.equal(exposed.status, 200);
const wrapped = JSON.parse(dec.decode(from64((await exposed.json()).envelope)));
assert.equal(wrapped.passwordWrap, undefined, "the server must never publish an offline master-password verifier");
assert.equal(wrapped.iterations, undefined);
assert.equal(wrapped.salt, env.salt);
const wrongToken = Buffer.from(await hkdf(await passwordKey(master), "vault-sync-auth-v1", 32)).toString("hex");
assert.equal((await fetch(url, { headers: { authorization: `Bearer ${wrongToken}` } })).status, 401);

// A person with the generated recovery code can still join and open the vault.
const recovered = await aes(recoveryKey, from64(wrapped.recoveryWrap), "rc", true);
assert.equal(b64(recovered), b64(raw));
const recoveredToken = Buffer.from(await hkdf(recovered, "vault-sync-auth-v1", 32)).toString("hex");
const vault = await fetch(url, { headers: { authorization: `Bearer ${recoveredToken}` } });
assert.equal(vault.status, 200);
const opened = JSON.parse(dec.decode(await aes(recovered, from64((await vault.json()).payload), "vault-v1", true)));
assert.equal(opened.items[0].password, "synthetic-secret");
console.log("Leaked sync code exposed no password wrap; generated recovery code still joined the synthetic vault");
