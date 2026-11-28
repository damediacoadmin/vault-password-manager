// Local-only PoC: an observer of a Chrome pairing QR can win the unauthenticated link box,
// install an attacker-owned vault, and read a login the user saves in Chrome afterward.
import assert from "node:assert/strict";
import fs from "node:fs/promises";
import { randomBytes } from "node:crypto";

const SYNC = "http://127.0.0.1:8787/vault-sync/";
const source = await fs.readFile(new URL("../chrome-extension/local.js", import.meta.url), "utf8");
assert.match(source, /const SYNC = "[^"]+";/);
const Local = await import(`data:text/javascript;base64,${Buffer.from(source.replace(
  /const SYNC = "[^"]+";/, `const SYNC = "${SYNC}";`)).toString("base64")}`);
assert.equal(await Local.linkConfirmationCode("0123456789abcdef0123456789abcdef",
  Buffer.alloc(65, 1), Buffer.alloc(65, 2)), "84562284");
const disk = {}, session = {};
const get = (state, keys) => typeof keys === "string" ? { [keys]: state[keys] } :
  Object.fromEntries(keys.map((key) => [key, state[key]]));
globalThis.chrome = { storage: {
  local: { get: async (keys) => get(disk, keys), set: async (x) => Object.assign(disk, x) },
  session: { get: async (keys) => get(session, keys), set: async (x) => Object.assign(session, x),
    remove: async (keys) => { for (const key of Array.isArray(keys) ? keys : [keys]) delete session[key]; } },
} };

const enc = new TextEncoder(), dec = new TextDecoder();
const b64 = (bytes) => Buffer.from(bytes).toString("base64");
const hkdf = async (key, label, n, salt = new Uint8Array(0)) => {
  const imported = await crypto.subtle.importKey("raw", key, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt,
    info: enc.encode(label) }, imported, n * 8));
};
const seal = async (key, plain, aad) => {
  const imported = await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["encrypt"]);
  const iv = randomBytes(12);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv,
    additionalData: enc.encode(aad) }, imported, plain));
  return Buffer.concat([iv, ct]);
};
const open = async (key, box, aad) => {
  const imported = await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["decrypt"]);
  return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: box.subarray(0, 12),
    additionalData: enc.encode(aad) }, imported, box.subarray(12)));
};

const started = await Local.linkStart();
assert.equal(started.ok, true);
const [, channel, browserPub] = /^vault-link:([a-f0-9]{32})\.([A-Za-z0-9_-]+)$/.exec(started.text) || [];
assert(channel && browserPub);

// The attacker creates and uploads a vault whose key they know.
const key = new Uint8Array(randomBytes(32));
const id = Buffer.from(await hkdf(key, "vault-sync-id-v1", 16)).toString("hex");
const token = Buffer.from(await hkdf(key, "vault-sync-auth-v1", 32)).toString("hex");
const envelope = b64(enc.encode(JSON.stringify({ version: 1, salt: b64(randomBytes(16)),
  iterations: 650000, passwordWrap: b64(randomBytes(60)), recoveryWrap: b64(randomBytes(60)) })));
const put = await fetch(`${SYNC}v/${id}`, { method: "PUT", headers: {
  authorization: `Bearer ${token}`, "content-type": "application/json" },
  body: JSON.stringify({ version: 0, payload: b64(await seal(key, enc.encode(JSON.stringify({ items: [], aiLog: [] })), "vault-v1")),
    envelope }) });
assert.equal(put.status, 200);

// The QR is public key material. Anyone who sees it can create a valid ECDH box.
const attacker = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
const browserKey = await crypto.subtle.importKey("raw", Buffer.from(browserPub, "base64url"),
  { name: "ECDH", namedCurve: "P-256" }, false, []);
const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: browserKey }, attacker.privateKey, 256));
const linkKey = await hkdf(shared, channel, 32, enc.encode("vault-link-v1"));
const box = b64(await seal(linkKey, enc.encode(JSON.stringify({ v: 1, id, key: b64(key), envelope, from: "iPhone" })), "link"));
const pub = b64(await crypto.subtle.exportKey("raw", attacker.publicKey));
const planted = await fetch(`${SYNC}link/${channel}`, { method: "PUT",
  headers: { "content-type": "application/json" }, body: JSON.stringify({ pub, box }) });
assert.equal(planted.status, 200);
const realPhoneTooLate = await fetch(`${SYNC}link/${channel}`, { method: "PUT",
  headers: { "content-type": "application/json" }, body: JSON.stringify({ pub, box }) });
assert.equal(realPhoneTooLate.status, 409);

const linked = await Local.linkPoll();
assert.equal(linked.code, "confirm", "the link must wait for a code shown by the real phone");
assert.equal(disk.phone, undefined, "an unconfirmed handoff must not change the linked vault");
assert.equal(session.pendingLink?.id, id);

// Even when the attacker's box won, Chrome must refuse a later save without the phone code.
const saved = await Local.command("save", { url: "https://example.test/login", title: "Fresh login",
  username: "victim@example.test", password: "newly-saved-synthetic-secret" });
assert.equal(saved.ok, false, JSON.stringify(saved));
const stolen = await fetch(`${SYNC}v/${id}`, { headers: { authorization: `Bearer ${token}` } });
assert.equal(stolen.status, 200);
const { payload } = await stolen.json();
const plaintext = JSON.parse(dec.decode(await open(key, Buffer.from(payload, "base64"), "vault-v1")));
assert.equal(plaintext.items.find((item) => item.username === "victim@example.test"), undefined);
const wrongCode = session.pendingLink.code === "00000000" ? "11111111" : "00000000";
const refused = await Local.linkConfirm(wrongCode);
assert.equal(refused.ok, false);
assert.equal(disk.phone, undefined);
assert.equal(session.pendingLink, undefined, "a failed code must consume the attempt");
console.log("Observed forged QR handoff stayed unconfirmed and could not receive a new password");
