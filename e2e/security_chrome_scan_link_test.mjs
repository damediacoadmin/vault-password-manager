// Linking Chrome by scanning only, end to end against the local Worker with a Debug test vault.
// The real Chrome code (chrome-extension/local.js, with chrome.storage stubbed in memory) is the
// receiver; the "iPhone" is the Mac test build running the same Swift sender the iPhone uses.
// Nothing is typed: both sides compute the same match number and the user clicks They Match.
// No production sync address or real vault is used.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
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
  local: { get: async (keys) => get(disk, keys), set: async (x) => Object.assign(disk, x), remove: async (keys) => remove(disk, keys) },
  session: { get: async (keys) => get(session, keys), set: async (x) => Object.assign(session, x),
    remove: async (keys) => remove(session, keys), setAccessLevel: async () => {} },
} };
const base = { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${sync}v/` };
const phoneRun = (extra) => execFileSync(app, [], { env: { ...base, ...extra }, timeout: 60_000 }).toString();
let passed = 0;
const check = (name, ok) => { assert.ok(ok, name); passed++; console.log(`PASS  ${name}`); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const reset = () => { for (const k of Object.keys(disk)) delete disk[k]; for (const k of Object.keys(session)) delete session[k]; };

// The Swift sender in the background ("the iPhone"), with its output as it comes.
function startPhone(qr, extra = {}) {
  const child = spawn(app, [], { env: { ...base, VAULT_TEST_LINK_MAC: qr, ...extra } });
  let out = "";
  child.stdout.on("data", (d) => { out += d; });
  const done = new Promise((resolve) => child.on("exit", () => resolve(out)));
  const line = async (re, ms = 60_000) => { const end = Date.now() + ms; while (Date.now() < end) { const m = out.match(re); if (m) return m; await sleep(100); } throw new Error(`timed out waiting for ${re}\n${out}`); };
  return { child, done, line, get out() { return out; } };
}
// Polls Chrome until it reaches one of the wanted steps.
async function until(codes, ms = 30_000) {
  const end = Date.now() + ms;
  for (;;) {
    const p = await Local.link2Poll();
    if (codes.includes(p.code) || p.ok) return p;
    if (p.code === "error" || p.code === "expired" || Date.now() > end) return p;
    await sleep(300);
  }
}

const health = await fetch(`${sync}link/${"0".repeat(32)}`).catch(() => null);
assert.equal(health?.status, 404, "start npx wrangler dev --local --port 8787 first");

try {
  assert.match(phoneRun({ VAULT_TEST_SYNC: "1" }), /UPLOADED [a-f0-9]{32}/);

  // 1. Cancel in Chrome after the iPhone already sent: nothing is saved.
  {
    reset();
    const { text } = await Local.link2Start("Chrome on this Mac");
    check("Chrome shows a scan-only code the iPhone reads", /^vault-chrome2:[0-9a-f]{32}\.[A-Za-z0-9_-]{44}\.[A-Za-z0-9_-]+$/.test(text));
    const p = startPhone(text);
    const c = await until(["compare"]);
    const [, phoneNumber] = await p.line(/NUMBER (\d{3} \d{3})/);
    check("Chrome and the iPhone show the same number", c.code === "compare" && c.number === phoneNumber && c.from === "Test iPhone");
    await p.line(/SENT/);
    for (let i = 0; i < 3; i++) assert.equal((await Local.link2Poll()).code, "compare");
    check("nothing saved in Chrome while the numbers are compared", disk.phone === undefined && session.lkey === undefined);
    Local.link2Cancel();
    check("Cancel in Chrome ends the link with nothing saved", (await Local.link2Poll()).code === "expired" && disk.phone === undefined);
  }

  // 2. The real thing: They Match in Chrome, Face ID on the iPhone, then Chrome unlocks and lists logins.
  {
    reset();
    const { text } = await Local.link2Start("Chrome on this Mac");
    const p = startPhone(text);
    const c = await until(["compare"]);
    const [, phoneNumber] = await p.line(/NUMBER (\d{3} \d{3})/);
    check("same number on both", c.number === phoneNumber);
    Local.link2Match();
    await p.line(/SENT/);
    const done = await until(["done"]);
    check("Chrome links after They Match", done.ok === true && typeof disk.phone?.envelope === "string" && disk.mode === "phone");
    const list = await Local.command("logins", { url: "https://login.example.test" });
    check("Chrome unlocked and lists the vault's logins", list.ok === true && list.logins.length === 2);
    check("Chrome starts from the iPhone's newest version marker", disk.phone.version >= 1);
    await Local.command("lock", {});
    check("Chrome unlocks with the iPhone's master password", (await Local.command("unlock", { master: "test-only-not-real-0" })).state === "unlocked");
    const env = JSON.parse(Buffer.from(disk.phone.envelope, "base64").toString());
    check("no Face ID wrap reached Chrome", env.bioWrap === undefined && env.bioKey === undefined && !!env.passwordWrap);
    await Local.command("lock", {});
  }

  // 3. Someone who grabs the iPhone's hello cannot open it; Chrome shows no number.
  {
    reset();
    const { text } = await Local.link2Start("Chrome on this Mac");
    const channel = text.slice("vault-chrome2:".length, "vault-chrome2:".length + 32);
    const p = startPhone(text, { VAULT_TEST_HANDSHAKE_SECONDS: "5" });
    let stolen;
    for (let i = 0; i < 100 && stolen?.status !== 200; i++) { stolen = await fetch(`${sync}link/${channel}`); if (stolen.status !== 200) await sleep(100); }
    const { pub, box } = await stolen.json();
    const thief = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
    const phonePub = await crypto.subtle.importKey("raw", Buffer.from(pub, "base64"), { name: "ECDH", namedCurve: "P-256" }, false, []);
    const shared = await crypto.subtle.deriveBits({ name: "ECDH", public: phonePub }, thief.privateKey, 256);
    const hk = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveBits"]);
    const raw = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: new TextEncoder().encode("vault-link-mac-v2"),
      info: new TextEncoder().encode(channel) }, hk, 256);
    const key = await crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["decrypt"]);
    const combined = Buffer.from(box, "base64");
    const opened = await crypto.subtle.decrypt({ name: "AES-GCM", iv: combined.subarray(0, 12),
      additionalData: new TextEncoder().encode("lm2-hello") }, key, combined.subarray(12)).then(() => true, () => false);
    check("an observer who takes the hello cannot open it", !opened);
    check("the iPhone gets no answer and sends nothing", /ERROR noAnswer/.test(await p.done));
    check("Chrome shows no number", (await Local.link2Poll()).code === "waiting");
    Local.link2Cancel();
  }

  // 4. A racer who says hello first: the real iPhone never shows a number.
  {
    reset();
    const { text } = await Local.link2Start("Chrome on this Mac");
    const racer = startPhone(text);
    const c = await until(["compare"]);
    const [, racerNumber] = await racer.line(/NUMBER (\d{3} \d{3})/);
    const real = startPhone(text, { VAULT_TEST_HANDSHAKE_SECONDS: "5" });
    const out = await real.done;
    check("after a race the real iPhone shows no number", /ERROR noAnswer/.test(out) && !/NUMBER/.test(out));
    check("Chrome shows the racer's number, which the iPhone never showed", c.number === racerNumber);
    Local.link2Cancel(); racer.child.kill("SIGTERM");
    check("nothing saved in Chrome", disk.phone === undefined);
  }

  // 5. A package from any other key is refused, and the attempt ends.
  {
    reset();
    const { text } = await Local.link2Start("Chrome on this Mac");
    const channel = text.slice("vault-chrome2:".length, "vault-chrome2:".length + 32);
    const p = startPhone(text, { VAULT_TEST_SEND_GO: path.join(root, "e2e", ".never") });
    await until(["compare"]);
    const other = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
    const otherPub = Buffer.from(await crypto.subtle.exportKey("raw", other.publicKey)).toString("base64");
    await fetch(`${sync}link/${await Local.link2Sub("vault", channel)}`, { method: "PUT", headers: { "content-type": "application/json" },
      body: JSON.stringify({ pub: otherPub, box: Buffer.alloc(80, 1).toString("base64") }) });
    Local.link2Match();
    const r = await until(["done"]);
    check("a package from another key is refused", r.code === "error" && disk.phone === undefined);
    p.child.kill("SIGTERM");
  }

  // 6. An expired code is refused.
  {
    reset();
    await Local.link2Start("Chrome on this Mac");
    const realNow = Date.now;
    Date.now = () => realNow() + 10 * 60 * 1000;
    try { check("an expired code is refused", (await Local.link2Poll()).code === "expired"); } finally { Date.now = realNow; }
  }

  // 7. Swift and JavaScript agree on the number for fixed inputs.
  {
    const n = await Local.link2Number("c", new Uint8Array(65).fill(1), new Uint8Array(65).fill(2), new Uint8Array(32).fill(3), new Uint8Array(32).fill(4));
    check("Chrome computes the same match number as the Swift test vector", n === "866 687");
  }
  console.log(`${passed}/${passed} chrome scan-link checks passed`);
} finally {
  phoneRun({ VAULT_TEST_CLEANUP: "1" });
}
