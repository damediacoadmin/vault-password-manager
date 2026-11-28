// A web page can request passive login counts through its content script. Those requests
// must not refresh Chrome's 30-minute vault unlock timer without a user action.
import assert from "node:assert/strict";

const raw = new Uint8Array(32).fill(7), iv = new Uint8Array(12).fill(3);
const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
const ciphertext = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv,
  additionalData: new TextEncoder().encode("vault-v1") }, key,
  new TextEncoder().encode(JSON.stringify({ items: [] }))));
const sealed = Buffer.concat([iv, ciphertext]).toString("base64");
const local = { mode: "phone", phone: { id: "synthetic-id", sealed, version: 1 } };
const t0 = 1_700_000_000_000;
const session = { lkey: Buffer.from(raw).toString("base64"), lastUse: t0 };
const realNow = Date.now;
Date.now = () => t0;
let listener;
globalThis.chrome = {
  runtime: { id: "testid", getURL: (s) => `chrome-extension://testid/${s}`,
    getManifest: () => ({ version: "1" }), onMessage: { addListener(fn) { listener = fn; } } },
  tabs: { onRemoved: { addListener() {} } },
  storage: {
    local: { async get(keys) { return Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((k) => [k, local[k]])); },
      async set(x) { Object.assign(local, x); } },
    session: { async get(keys) { return Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((k) => [k, session[k]])); },
      async set(x) { Object.assign(session, x); }, async remove(keys) { for (const k of keys) delete session[k]; } },
  },
};
globalThis.fetch = async () => { throw new Error("network disabled in audit test"); };
await import("../chrome-extension/background.js");
const page = { id: "testid", tab: { id: 1 }, frameId: 0, url: "https://evil.test/login" };
const send = (message, sender) => new Promise((resolve) => listener(message, sender, resolve));
const ask = () => send({ type: "page-logins" }, page);
try {
  Date.now = () => t0 + 29 * 60_000;
  assert.equal((await ask()).ok, true);
  assert.equal(session.lastUse, t0, "a passive page request must not reset the idle timer");
  const active = await send({ type: "search", q: "test" }, { id: "testid", url: "chrome-extension://testid/popup.html" });
  assert.equal(active.ok, true);
  assert.equal(session.lastUse, t0 + 29 * 60_000, "a deliberate extension search should refresh the idle timer");
  Date.now = () => t0 + 59 * 60_000 + 1;
  const expired = await ask();
  assert.equal(expired.ok, false, "passive page requests must not keep the vault unlocked");
  assert.equal(session.lkey, undefined);
  console.log("Passive web-page requests did not extend Chrome's 30-minute unlock");
} finally { Date.now = realNow; }
