// Linking a Mac by scanning one QR code, end to end against the local Worker with Debug test vaults.
// Nothing is typed: both sides show the same match number and the user clicks They Match on each.
// The "iPhone" is the Mac test build in the default test namespace (it runs the same Swift sender the
// iPhone uses); the "Mac" is a second copy in its own namespace (VAULT_TEST_SLOT=b), with no vault.
// No production sync address or real vault is used.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP || path.join(root, "build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault");
const sync = "http://127.0.0.1:8787/vault-sync/";
const base = { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${sync}v/` };
const run = (extra) => execFileSync(app, [], { env: { ...base, ...extra }, timeout: 90_000 }).toString();
const phoneRun = (extra) => run(extra);
const mac = (extra) => run({ VAULT_TEST_SLOT: "b", ...extra });
const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "vault-mac-link-"));
let passed = 0;
const check = (name, ok) => { assert.ok(ok, name); passed++; console.log(`PASS  ${name}`); };

// Starts one side in the background and returns helpers to read its lines as they come.
function start(extra) {
  const child = spawn(app, [], { env: { ...base, ...extra } });
  let out = "";
  const waiters = [];
  child.stdout.on("data", (d) => { out += d; for (const w of [...waiters]) w(); });
  const done = new Promise((resolve) => child.on("exit", () => { for (const w of [...waiters]) w(); resolve(out); }));
  const line = (re, ms = 60_000) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`timed out waiting for ${re}\n${out}`)), ms);
    const test = () => { const m = out.match(re); if (m) { clearTimeout(timer); waiters.splice(waiters.indexOf(test), 1); resolve(m); } };
    waiters.push(test); test();
  });
  return { child, line, done, get out() { return out; } };
}
const startMac = (extra = {}) => start({ VAULT_TEST_SLOT: "b", VAULT_TEST_LINK_MAC_START: "1", ...extra });
const startPhone = (qr, extra = {}) => start({ VAULT_TEST_LINK_MAC: qr, ...extra });

const health = await fetch(`${sync}link/${"0".repeat(32)}`).catch(() => null);
assert.equal(health?.status, 404, "start npx wrangler dev --local --port 8787 first");
const cleanMac = () => mac({ VAULT_TEST_CLEANUP: "1" });
const presence = () => mac({ VAULT_TEST_PRESENCE: "1" });

try {
  cleanMac();
  const seeded = phoneRun({ VAULT_TEST_SYNC: "1" });
  const vaultID = seeded.match(/UPLOADED ([a-f0-9]{32})/)?.[1];
  assert.ok(vaultID, seeded);

  // 1. Cancel on the Mac after the iPhone already sent: the Mac takes nothing.
  {
    const matchFile = path.join(tmp, "match-cancel");
    const m = startMac({ VAULT_TEST_LINK_MATCH_FILE: matchFile });
    const [, qr] = await m.line(/QR (\S+)/);
    const p = startPhone(qr);
    const [, macNumber] = await m.line(/NUMBER (\d{3} \d{3}) FROM/);
    const [, phoneNumber] = await p.line(/NUMBER (\d{3} \d{3})/);
    check("both sides show the same match number", macNumber === phoneNumber);
    await p.line(/SENT/);
    check("nothing on the Mac while the numbers are being compared", /PRESENCE missing key=false/.test(presence()));
    await fs.writeFile(matchFile, "cancel");
    const out = await m.done;
    check("Cancel on the Mac ends the link", /CANCELLED/.test(out) && !/RECEIVED|JOINED|STORED_BEFORE_MATCH/.test(out));
    check("no vault or key on the Mac after Cancel", /PRESENCE missing key=false/.test(presence()));
  }

  // 2. Someone who grabs the iPhone's hello cannot open it; the Mac then never shows a number and the
  //    iPhone gives up with nothing sent.
  {
    const go = path.join(tmp, "go");
    const m = startMac({ VAULT_TEST_LINK_GO: go, VAULT_TEST_LINK_POLL_SECONDS: "6" });
    const [, qr] = await m.line(/QR (\S+)/);
    const channel = qr.slice("vault-mac2:".length, "vault-mac2:".length + 32);
    const p = startPhone(qr, { VAULT_TEST_HANDSHAKE_SECONDS: "5" });
    let stolen;
    for (let i = 0; i < 100 && !(stolen?.status === 200); i++) {
      stolen = await fetch(`${sync}link/${channel}`);
      if (stolen.status !== 200) await new Promise((r) => setTimeout(r, 100));
    }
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
    await fs.writeFile(go, "go");
    check("the iPhone gets no answer and sends nothing", /ERROR noAnswer/.test(await p.done));
    check("the Mac shows no number", /TIMEOUT/.test(await m.done));
  }

  // 3. A racer who says hello first: the real iPhone never gets an answer, so it shows no number.
  {
    const matchFile = path.join(tmp, "match-race");
    const m = startMac({ VAULT_TEST_LINK_MATCH_FILE: matchFile, VAULT_TEST_LINK_POLL_SECONDS: "20" });
    const [, qr] = await m.line(/QR (\S+)/);
    const racer = startPhone(qr);
    const [, racerNumber] = await racer.line(/NUMBER (\d{3} \d{3})/);
    const real = startPhone(qr, { VAULT_TEST_HANDSHAKE_SECONDS: "5" });
    const realOut = await real.done;
    check("the real iPhone shows no number after a race", /ERROR noAnswer/.test(realOut) && !/NUMBER/.test(realOut));
    const [, macNumber] = await m.line(/NUMBER (\d{3} \d{3}) FROM/);
    check("the Mac shows the racer's number, which the iPhone never showed", macNumber === racerNumber);
    await fs.writeFile(matchFile, "cancel");
    await m.done; racer.child.kill("SIGTERM");
    check("still no vault on the Mac", /PRESENCE missing/.test(presence()));
  }

  // 4. An expired link is refused.
  {
    const m = startMac({ VAULT_TEST_LINK_AGE: "600" });
    check("an expired link is refused", /ERROR expired/.test(await m.done));
  }

  // 5. The real thing: same number, They Match on both, the Mac ends with the same items and the same
  //    master password, and syncs.
  {
    const matchFile = path.join(tmp, "match-ok");
    const m = startMac({ VAULT_TEST_LINK_MATCH_FILE: matchFile });
    const [, qr] = await m.line(/QR (\S+)/);
    const p = startPhone(qr);
    const [, macNumber] = await m.line(/NUMBER (\d{3} \d{3}) FROM Test iPhone/);
    const [, phoneNumber] = await p.line(/NUMBER (\d{3} \d{3})/);
    check("same number on both screens", macNumber === phoneNumber);
    await p.line(/SENT/);
    await fs.writeFile(matchFile, "match");
    const out = await m.done;
    check("the Mac stored nothing before They Match", !/STORED_BEFORE_MATCH/.test(out) && /MATCHED/.test(out));
    check("the Mac joins the same vault", out.includes(`JOINED ${vaultID} items=4`));
    const macItems = out.split("\n").filter((l) => l.startsWith("ITEM ")).sort().join("\n");
    const phoneItems = phoneRun({ VAULT_TEST_PULL: "1" }).split("\n").filter((l) => l.startsWith("ITEM "))
      .map((l) => l.split(" | ").slice(0, 2).join(" | ")).sort().join("\n");
    check("same items on both sides", macItems === phoneItems && macItems.split("\n").length === 4);
    check("the Mac has a vault now", /PRESENCE present/.test(presence()));
    const synced = mac({ VAULT_TEST_SYNC_NOW: "1" });
    check("the Mac opens with the iPhone's master password and syncs", /SYNC Up to date/.test(synced));
  }
  console.log(`${passed}/${passed} mac-link checks passed`);
} finally {
  try { cleanMac(); } catch {}
  await fs.rm(tmp, { recursive: true, force: true });
}
