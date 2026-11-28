// Run with: node --experimental-default-type=module e2e/security_domain_test.mjs
import assert from "node:assert/strict";
import { command, matches } from "../chrome-extension/local.js";

assert.equal(matches("https://example.com", "https://login.example.com"), true);
assert.equal(matches("https://alice.github.io", "https://evil.github.io"), false);
assert.equal(matches("https://alice.pages.dev", "https://evil.pages.dev"), false);
assert.equal(matches("https://accounts.google.com", "https://mail.google.com"), false);

// A local, encrypted throwaway vault proves the actual fill command's behavior.
// Network access is disabled so this test cannot contact the configured sync server.
globalThis.fetch = async () => { throw new Error("network disabled in audit test"); };
const raw = new Uint8Array(32).fill(7);
const iv = new Uint8Array(12).fill(3);
const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt"]);
const item = { id: "test-login", kind: "login", title: "Alice", username: "alice", password: "throwaway-secret", urls: ["https://alice.github.io"] };
const plaintext = new TextEncoder().encode(JSON.stringify({ items: [item] }));
const ciphertext = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: new TextEncoder().encode("vault-v1") }, key, plaintext));
const sealed = new Uint8Array(iv.length + ciphertext.length);
sealed.set(iv); sealed.set(ciphertext, iv.length);
const local = { phone: { id: "synthetic-id", sealed: Buffer.from(sealed).toString("base64"), version: 1 } };
const session = { lkey: Buffer.from(raw).toString("base64"), lastUse: Date.now() };
globalThis.chrome = { storage: {
  local: { async get(k) { return { [k]: local[k] }; }, async set(x) { Object.assign(local, x); } },
  session: { async get(keys) { return Object.fromEntries(keys.map((k) => [k, session[k]])); }, async set(x) { Object.assign(session, x); }, async remove(keys) { for (const k of keys) delete session[k]; } },
} };
const r = await command("fill", { id: item.id, url: "https://evil.github.io" });
assert.equal(r.ok, false, "a different tenant must not receive Alice's password");
const insecure = await command("fill", { id: item.id, url: "http://alice.github.io" });
assert.equal(insecure.ok, false, "a plain HTTP page must not receive a saved password");
console.log("Chrome site boundary checks passed");
