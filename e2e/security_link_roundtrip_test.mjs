// Local Worker plus Debug test vault: the real Swift sender and Chrome receiver agree on
// the confirmation code. No production sync address or real vault is used.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const sync = "http://127.0.0.1:8787/vault-sync/";
const source = await fs.readFile(new URL("../chrome-extension/local.js", import.meta.url), "utf8");
assert.match(source, /const SYNC = "[^"]+";/);
const Local = await import(`data:text/javascript;base64,${Buffer.from(source.replace(
  /const SYNC = "[^"]+";/, `const SYNC = "${sync}";`)).toString("base64")}`);
const disk = {}, session = {};
const get = (state, keys) => Object.fromEntries((Array.isArray(keys) ? keys : [keys]).map((key) => [key, state[key]]));
const remove = (state, keys) => { for (const key of Array.isArray(keys) ? keys : [keys]) delete state[key]; };
globalThis.chrome = { storage: {
  local: { get: async (keys) => get(disk, keys), set: async (x) => Object.assign(disk, x),
    remove: async (keys) => remove(disk, keys) },
  session: { get: async (keys) => get(session, keys), set: async (x) => Object.assign(session, x),
    remove: async (keys) => remove(session, keys), setAccessLevel: async () => {} },
} };
const phone = (extra) => execFileSync(app, [], { env: { ...process.env, VAULT_TEST_MODE: "1",
  VAULT_TEST_SYNC_URL: `${sync}v/`, ...extra }, timeout: 60_000 }).toString();

const health = await fetch(`${sync}link/${"0".repeat(32)}`).catch(() => null);
assert.equal(health?.status, 404, "start npx wrangler dev --local --port 8787 first");
try {
  assert.match(phone({ VAULT_TEST_SYNC: "1" }), /UPLOADED [a-f0-9]{32}/);
  const request = await Local.linkStart();
  const fakePair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
  const fakePub = new Uint8Array(await crypto.subtle.exportKey("raw", fakePair.publicKey));
  let fakeChannel;
  do { fakeChannel = randomBytes(16).toString("hex"); }
  while ((await Local.browserCheckCode(fakeChannel, fakePub)) === request.browserCode);
  const fakeQR = `vault-link:${fakeChannel}.${Buffer.from(fakePub).toString("base64url")}`;
  const fakeAttempt = phone({ VAULT_TEST_LINK: fakeQR, VAULT_TEST_BROWSER_CODE: request.browserCode });
  const fakeBox = await fetch(`${sync}link/${fakeChannel}`);
  if (fakeBox.ok) {
    // Before the fix, the fake QR's private key opened the phone's box and the synced vault.
    const { pub, box } = await fakeBox.json();
    const phonePub = await crypto.subtle.importKey("raw", Buffer.from(pub, "base64"),
      { name: "ECDH", namedCurve: "P-256" }, false, []);
    const shared = await crypto.subtle.deriveBits({ name: "ECDH", public: phonePub }, fakePair.privateKey, 256);
    const hkdf = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveBits"]);
    const linkRaw = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256",
      salt: new TextEncoder().encode("vault-link-v1"), info: new TextEncoder().encode(fakeChannel) }, hkdf, 256);
    const linkKey = await crypto.subtle.importKey("raw", linkRaw, "AES-GCM", false, ["decrypt"]);
    const combined = Buffer.from(box, "base64");
    const message = JSON.parse(new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM",
      iv: combined.subarray(0, 12), additionalData: new TextEncoder().encode("link") }, linkKey, combined.subarray(12))));
    const raw = Buffer.from(message.key, "base64");
    const authKey = await crypto.subtle.importKey("raw", raw, "HKDF", false, ["deriveBits"]);
    const token = Buffer.from(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256",
      salt: new Uint8Array(0), info: new TextEncoder().encode("vault-sync-auth-v1") }, authKey, 256)).toString("hex");
    const vault = await fetch(`${sync}v/${message.id}`, { headers: { authorization: `Bearer ${token}` } });
    const sealed = Buffer.from((await vault.json()).payload, "base64");
    const vaultKey = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["decrypt"]);
    const opened = JSON.parse(new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM",
      iv: sealed.subarray(0, 12), additionalData: new TextEncoder().encode("vault-v1") }, vaultKey, sealed.subarray(12))));
    assert.equal(opened.items[0].password, "harbor-Tangle-7-velvet-Orbit");
    console.log("Pre-fix fake QR decrypted the synthetic vault password");
  }
  assert.match(fakeAttempt, /ERROR/);
  assert.equal(fakeBox.status, 404,
    "a QR with a different Chrome check code must never receive the vault key");
  const sent = phone({ VAULT_TEST_LINK: request.text, VAULT_TEST_BROWSER_CODE: request.browserCode });
  const code = sent.match(/LINKED ([0-9]{8})/)?.[1];
  assert(code, `Swift sender did not return a confirmation code: ${sent}`);
  assert.equal((await Local.linkPoll()).code, "confirm");
  assert.equal(session.pendingLink.code, code, "Swift and Chrome must derive the same code");
  assert.equal(disk.phone, undefined, "Chrome must remain unlinked before confirmation");
  assert.equal((await Local.linkConfirm(code)).ok, true);
  assert.equal(session.pendingLink, undefined);
  assert.equal(typeof disk.phone.envelope, "string", "the encrypted handoff must include the local password wrap");
  const list = await Local.command("logins", { url: "https://login.example.test" });
  assert.equal(list.ok, true);
  assert.equal(list.logins.length, 2);
  const published = await fetch(`${sync}v/${disk.phone.id}/envelope`);
  const recoveryOnly = JSON.parse(Buffer.from((await published.json()).envelope, "base64").toString());
  assert.equal(recoveryOnly.passwordWrap, undefined);
  assert.equal((await Local.command("lock", {})).state, "locked");
  assert.equal((await Local.command("unlock", { master: "test-only-not-real-0" })).state, "unlocked");
  disk.phone.envelope = Buffer.from(JSON.stringify(recoveryOnly)).toString("base64");
  await Local.command("lock", {});
  assert.equal((await Local.command("unlock", { master: "test-only-not-real-0" })).code, "relink");
  console.log("Phone code confirmed the local handoff; Chrome later unlocked with its local password wrap, absent from sync");
} finally {
  phone({ VAULT_TEST_CLEANUP: "1" });
}
