// Run with: node --experimental-default-type=module e2e/security_otp_tenant_test.mjs
// Synthetic encrypted vault and mocked Chrome APIs. All network calls are blocked.
import assert from "node:assert/strict";

const item = { id: "test-login", kind: "login", title: "Alice", username: "alice", password: "throwaway-secret",
  urls: ["https://alice.github.io"], otp: "JBSWY3DPEHPK3PXP" };
const raw = new Uint8Array(32).fill(7), iv = new Uint8Array(12).fill(3);
const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
const ciphertext = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv,
  additionalData: new TextEncoder().encode("vault-v1") }, key,
  new TextEncoder().encode(JSON.stringify({ items: [item] }))));
const sealed = new Uint8Array(iv.length + ciphertext.length);
sealed.set(iv); sealed.set(ciphertext, iv.length);
const local = { mode: "phone", phone: { id: "synthetic-id", sealed: Buffer.from(sealed).toString("base64"), version: 1 } };
const session = { lkey: Buffer.from(raw).toString("base64"), lastUse: Date.now() };
const sent = [];
let listener;
globalThis.chrome = {
  runtime: { id: "testid", getURL: (s) => `chrome-extension://testid/${s}`, getManifest: () => ({ version: "1" }),
    onMessage: { addListener(fn) { listener = fn; } } },
  tabs: { onRemoved: { addListener() {} }, async sendMessage(tabId, msg) { sent.push({ tabId, msg }); } },
  storage: {
    local: { async get(keys) { return Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((k) => [k, local[k]])); },
      async set(x) { Object.assign(local, x); } },
    session: { async get(keys) { return Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((k) => [k, session[k]])); },
      async set(x) { Object.assign(session, x); }, async remove(keys) { for (const k of Array.isArray(keys) ? keys : [keys]) delete session[k]; } },
  },
};
globalThis.fetch = async (url) => {
  if (String(url).endsWith("manifest.json")) return { async json() { return { version: "1" }; } };
  throw new Error("network disabled in audit test");
};
await import("../chrome-extension/background.js");
const send = (msg, sender) => new Promise((resolve) => listener(msg, sender, resolve));
const page = (url) => ({ id: "testid", tab: { id: 1 }, frameId: 0, url });
const frame = (token) => ({ id: "testid", tab: { id: 1 }, frameId: 1, url: `chrome-extension://testid/menu.html#${token}` });

const alice = await send({ type: "open-menu", mode: "login" }, page("https://alice.github.io/login"));
assert.equal(alice.ok, true);
const fill = await send({ type: "menu-fill", token: alice.token, id: item.id }, frame(alice.token));
assert.equal(fill.ok, true);
const evil = await send({ type: "open-menu", mode: "otp" }, page("https://evil.github.io/otp"));
const data = await send({ type: "menu-data", token: evil.token }, frame(evil.token));
console.log(`other tenant: ${data.logins.length} logins, 2FA code offered: ${!!data.code}`);
assert.equal(data.logins.length, 0, "the password match fix is active");
assert.equal(data.code, null, "a remembered code must not be offered on another tenant");
const code = await send({ type: "menu-code", token: evil.token, id: item.id }, frame(evil.token));
assert.equal(code.ok, false, "a menu cannot fill another site's code");
assert.equal(sent.some(({ msg }) => msg.type === "vault-fill" && msg.only === "code"), false);
