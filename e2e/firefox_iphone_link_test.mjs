// End-to-end test of the Firefox build: link Firefox to the iPhone by QR code (the Debug Mac app in
// test mode plays the iPhone) against a local worker, then fill, generate, save, update, lock,
// wrong and right master password. Same steps as
// chrome_iphone_link_test.mjs, in a throwaway Firefox profile with the add-on loaded temporarily.
// Run: node scripts/build-firefox.mjs && node e2e/firefox_iphone_link_test.mjs
// Needs Firefox in /Applications (or FIREFOX=<binary>) and the local worker on port 8787.
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { createSecureSite } from "./https_site.mjs";
import { launchFirefox } from "./firefox_bidi.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXT = `${ROOT}/build/firefox-extension`;
const LOCAL_SYNC = "http://127.0.0.1:8787/vault-sync/";
const APP = process.env.VAULT_APP || `${ROOT}/build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault`;
const UUID = "6f1c2a4e-8b0d-4c3e-9a77-5d2e1f0a9b11";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (n, ok, x = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${n}${x ? "  " + x : ""}`);
const phone = (env) => execFileSync(APP, [], { env: { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${LOCAL_SYNC}v/`, ...env }, timeout: 60000 }).toString();

if (!fs.existsSync(`${EXT}/manifest.json`)) throw new Error("Build it first: node scripts/build-firefox.mjs");
const worker = await fetch(`${LOCAL_SYNC}link/${"0".repeat(32)}`).catch(() => null);
if (!worker || worker.status !== 404) throw new Error("Start the local worker on port 8787 before this test.");
const testExt = fs.mkdtempSync(path.join(os.tmpdir(), "vault-test-firefox-ext-"));
fs.cpSync(EXT, testExt, { recursive: true });
fs.writeFileSync(path.join(testExt, "local.js"), fs.readFileSync(path.join(testExt, "local.js"), "utf8")
  .replace(/const SYNC = "[^"]+";/, `const SYNC = "${LOCAL_SYNC}";`));
const manifest = JSON.parse(fs.readFileSync(path.join(testExt, "manifest.json"), "utf8"));
manifest.host_permissions = [`${LOCAL_SYNC}*`];
fs.writeFileSync(path.join(testExt, "manifest.json"), JSON.stringify(manifest));
check("test vault uploaded to sync", /UPLOADED/.test(phone({ VAULT_TEST_SYNC: "1" })));
const web = await createSecureSite(8766);
const ff = await launchFirefox({
  binary: process.env.FIREFOX || undefined,
  prefs: {
    "extensions.webextensions.uuids": JSON.stringify({ "vault@damediaco.com": UUID }),
    "network.dns.localDomains": "login.example.test",
    // MV3 host permissions are granted at install for a temporary add-on, like a user accepting them.
    "extensions.originControls.grantByDefault": true,
  },
});
const POPUP = `moz-extension://${UUID}/popup.html`;
const site = (p) => `https://login.example.test:8766/${p}`;

// Helpers that run inside a page.
const click = (ctx, sel, text = "") => ff.run(ctx, (s, t) => {
  s = JSON.parse(s); t = JSON.parse(t);
  const el = [...document.querySelectorAll(s)].find((e) => !t || e.textContent.includes(t));
  if (!el) return false; el.click(); return true;
}, sel, text);
const fill = (ctx, sel, value) => ff.run(ctx, (s, v) => {
  const el = document.querySelector(JSON.parse(s)); if (!el) return false;
  el.focus(); el.value = JSON.parse(v); el.dispatchEvent(new Event("input", { bubbles: true })); el.dispatchEvent(new Event("change", { bubbles: true })); return true;
}, sel, value);
const text = (ctx, sel) => ff.run(ctx, (s) => document.querySelector(JSON.parse(s))?.textContent ?? null, sel);
const value = (ctx, sel) => ff.run(ctx, (s) => document.querySelector(JSON.parse(s))?.value ?? null, sel);
const has = (ctx, sel, t = "") => ff.waitFor(ctx, (s, tt) => [...document.querySelectorAll(JSON.parse(s))].some((e) => !JSON.parse(tt) || e.textContent.includes(JSON.parse(tt))), { args: [sel, t], timeout: 20000 });

let pop;
try {
  await ff.install(testExt);
  check("Firefox loads the add-on (manifest accepted)", true);
  pop = await ff.newTab(POPUP);
  await has(pop, "h1");
  check("popup names Firefox, not Chrome", (await text(pop, "h1")) === "Connect Firefox");
  await click(pop, "button", "Link with iPhone");
  await has(pop, ".qr[data-link]");
  const link = await ff.run(pop, () => document.querySelector(".qr").getAttribute("data-link"));
  check("extension shows a scan-only QR code", /^vault-chrome2:[0-9a-f]{32}\.[A-Za-z0-9_-]{44}\.[A-Za-z0-9_-]+$/.test(link));
  const sender = spawn(APP, [], { env: { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${LOCAL_SYNC}v/`, VAULT_TEST_LINK_MAC: link } });
  let senderOut = ""; sender.stdout.on("data", (d) => { senderOut += d; });
  const senderDone = new Promise((r) => sender.on("exit", r));
  await ff.waitFor(pop, () => { const n = document.querySelector('[aria-label="Match number"]'); return n && !n.hidden && n.textContent.trim(); }, { timeout: 30000 });
  const shown = (await text(pop, '[aria-label="Match number"]')).trim();
  for (let i = 0; i < 100 && !/NUMBER/.test(senderOut); i++) await sleep(100);
  check("Firefox and iPhone show the same number, nothing typed", senderOut.includes(`NUMBER ${shown}`));
  await click(pop, "button", "They Match");
  await senderDone;
  check("iPhone side sent the sealed vault after Face ID", /SENT/.test(senderOut));
  await has(pop, "nav");
  check("Firefox linked, synced and unlocked", (await text(pop, "#state")) === "Unlocked");

  const page = await ff.newTab(site("login.html"));
  await ff.run(page, () => { document.querySelector("#u").focus(); document.querySelector("#u").click(); return true; });
  const menu = await ff.frame(page, "menu.html");
  await has(menu, ".row", "Example work");
  await sleep(600); await click(menu, ".row", "Example work"); await sleep(600);
  check("fills from the synced vault", (await value(page, "#p")) === "quartz-Ember-3-saddle-river");

  await ff.goto(page, site("signup.html"));
  await ff.run(page, () => { document.querySelector("#p1").focus(); document.querySelector("#p1").click(); return true; });
  const menu2 = await ff.frame(page, "menu.html");
  await has(menu2, ".row", "strong password");
  await sleep(600); await click(menu2, ".row", "strong password"); await sleep(500);
  const p1 = await value(page, "#p1");
  check("generates a strong password into the page", (p1 || "").length >= 16);
  await fill(page, "#u", "firefox-new@example.com");
  await click(page, "button", "Create account");
  await ff.waitFor(page, () => location.href.includes("welcome"), { timeout: 10000 });
  const bar = await ff.frame(page, "savebar.html");
  await has(bar, "#title", "Save your");
  await sleep(600); await click(bar, "#save"); await sleep(2000);
  const dump = phone({ VAULT_TEST_PULL: "1" });
  check("saved login reached the iPhone through sync", dump.includes(`ITEM Example | firefox-new@example.com | ${p1} | 0`));
  check("Firefox listed as a synced device", /DEVICE Firefox Firefox/.test(dump));

  await ff.goto(page, site("login.html"));
  await fill(page, "#u", "work@example.com"); await fill(page, "#p", "brand-New-Secret-42");
  await click(page, "button", "Log in");
  await ff.waitFor(page, () => location.href.includes("welcome"), { timeout: 10000 });
  const bar2 = await ff.frame(page, "savebar.html");
  await has(bar2, "#title", "Update");
  await sleep(600); await click(bar2, "#save"); await sleep(2000);
  check("password update synced, old one kept in history", phone({ VAULT_TEST_PULL: "1" }).includes("ITEM Example work | work@example.com | brand-New-Secret-42 | 1"));

  await ff.goto(pop, POPUP); await has(pop, "nav");
  await click(pop, "footer button.caps"); await has(pop, "body", "Unlock with iPhone");
  const unlock = () => ff.run(pop, () => { const b = [...document.querySelectorAll("button")].find((e) => e.textContent.includes("Unlock") && !e.textContent.includes("iPhone")); b.click(); return true; });
  await fill(pop, "input[type=password]", "wrong-password-123");
  await unlock();
  await has(pop, "p.red");
  check("wrong master password refused", (await text(pop, "p.red")).includes("Wrong"));
  await fill(pop, "input[type=password]", "test-only-not-real-0");
  await unlock();
  await has(pop, "nav").then(() => check("unlocks with the master password", true), () => check("unlocks with the master password", false));

} catch (e) {
  let seen = "";
  try { seen = (await ff.run(pop, () => document.body.innerText)).replace(/\s+/g, " ").slice(0, 200); } catch { /* closed */ }
  check("no unexpected error", false, String(e).slice(0, 200) + (seen ? `  popup shows: ${seen}` : ""));
}

await ff.close(); await web.close();
fs.rmSync(testExt, { recursive: true, force: true });
phone({ VAULT_TEST_CLEANUP: "1" });
console.log(results.join("\n"));
process.exit(results.every((r) => r.startsWith("PASS")) ? 0 : 1);
