// End-to-end test: link Chrome to the iPhone by QR code (scan-only, then the typed fallback). The Debug Mac app in test mode plays
// the iPhone (same ChromeLink code), against a local worker, with throwaway test vaults.
// Run: CFT="<Chrome for Testing binary>" node e2e/chrome_iphone_link_test.mjs
import { chromium } from "playwright-core";
import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { createSecureSite } from "./https_site.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXT = `${ROOT}/chrome-extension`;
const LOCAL_SYNC = "http://127.0.0.1:8787/vault-sync/";
const APP = `${ROOT}/build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault`;
const CFT = process.env.CFT;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (n, ok, x = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${n}${x ? "  " + x : ""}`);
const phone = (env) => execFileSync(APP, [], { env: { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${LOCAL_SYNC}v/`, ...env }, timeout: 60000 }).toString();

const worker = await fetch(`${LOCAL_SYNC}link/${"0".repeat(32)}`).catch(() => null);
if (!worker || worker.status !== 404) throw new Error("Start the local worker on port 8787 before this test.");
const testExt = fs.mkdtempSync(path.join(os.tmpdir(), "vault-test-extension-"));
fs.cpSync(EXT, testExt, { recursive: true });
fs.writeFileSync(path.join(testExt, "local.js"), fs.readFileSync(path.join(testExt, "local.js"), "utf8")
  .replace(/const SYNC = "[^"]+";/, `const SYNC = "${LOCAL_SYNC}";`));
const manifest = JSON.parse(fs.readFileSync(path.join(testExt, "manifest.json"), "utf8"));
manifest.host_permissions = [`${LOCAL_SYNC}*`];
fs.writeFileSync(path.join(testExt, "manifest.json"), JSON.stringify(manifest));
check("test vault uploaded to sync", /UPLOADED/.test(phone({ VAULT_TEST_SYNC: "1" })));
const web = await createSecureSite(8766);
const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vault-profile-"));
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: CFT, headless: false, viewport: { width: 1100, height: 760 },
  args: ["--headless=new", `--disable-extensions-except=${testExt}`, `--load-extension=${testExt}`, "--host-resolver-rules=MAP *.test 127.0.0.1", "--ignore-certificate-errors", "--no-first-run"],
});
const sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker");
const extId = sw.url().split("/")[2];
const site = (p) => `https://login.example.test:8766/${p}`;
const menu = (pg) => pg.frameLocator('iframe[src*="menu.html"]');
const unlockBtn = "button:has-text('Unlock'):not(:has-text('iPhone'))";

try {
  const pop = await ctx.newPage();
  await pop.setViewportSize({ width: 360, height: 580 });
  await pop.goto(`chrome-extension://${extId}/popup.html`);
  await pop.click("text=Link with iPhone");
  await pop.waitForSelector(".qr[data-link]");
  const link = await pop.getAttribute(".qr", "data-link");
  check("extension shows a scan-only QR code", /^vault-chrome2:[0-9a-f]{32}\.[A-Za-z0-9_-]{44}\.[A-Za-z0-9_-]+$/.test(link));
  const sender = spawn(APP, [], { env: { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${LOCAL_SYNC}v/`, VAULT_TEST_LINK_MAC: link } });
  let senderOut = ""; sender.stdout.on("data", (d) => { senderOut += d; });
  const senderDone = new Promise((r) => sender.on("exit", r));
  await pop.waitForSelector('[aria-label="Match number"]:not([hidden])', { timeout: 30000 });
  const shown = (await pop.textContent('[aria-label="Match number"]')).trim();
  for (let i = 0; i < 100 && !/NUMBER/.test(senderOut); i++) await sleep(100);
  check("Chrome and iPhone show the same number, nothing typed", senderOut.includes(`NUMBER ${shown}`) && (await pop.locator("input:visible").count()) === 0);
  await pop.click("button:has-text('They Match')");
  await senderDone;
  check("iPhone side sent the sealed vault after Face ID", /SENT/.test(senderOut));
  await pop.waitForSelector("nav", { timeout: 20000 });
  check("Chrome linked, synced and unlocked", (await pop.textContent("#state")) === "Unlocked");
  check("vault key is not on disk", !JSON.stringify(await sw.evaluate(() => chrome.storage.local.get(null))).includes("lkey"));

  const page = await ctx.newPage();
  // Clickjacking guard: a click the instant the list appears, or on a list the page made see-through,
  // does nothing.
  await page.goto(site("login.html")); await page.click("#u");
  await menu(page).locator(".row", { hasText: "Example work" }).click();
  await sleep(300);
  check("a click the moment the list appears is ignored", (await page.inputValue("#p")) === "");
  await sleep(700);
  await page.evaluate(() => { document.querySelector('iframe[src*="menu.html"]').style.opacity = "0.3"; });
  await sleep(700);
  await menu(page).locator(".row", { hasText: "Example work" }).click({ force: true });
  await sleep(300);
  check("a click on a see-through list is ignored", (await page.inputValue("#p")) === "");
  await page.goto(site("login.html")); await page.click("#u");
  await sleep(600); await menu(page).locator(".row", { hasText: "Example work" }).click();
  for (let i = 0; i < 30 && !(await page.inputValue("#p")); i++) await sleep(100);
  check("fills from the synced vault", (await page.inputValue("#p")) === "quartz-Ember-3-saddle-river");

  await page.goto(site("signup.html")); await page.click("#p1");
  await sleep(600); await menu(page).locator(".row", { hasText: "strong password" }).click(); await sleep(400);
  const p1 = await page.inputValue("#p1");
  await page.fill("#u", "chrome-new@example.com");
  await page.click("button:has-text('Create account')"); await page.waitForURL(/welcome/);
  const bar = page.frameLocator('iframe[src*="savebar.html"]');
  await bar.locator("#title", { hasText: "Save your" }).waitFor({ timeout: 8000 });
  await sleep(600); await bar.locator("#save").click(); await sleep(2000);
  const dump = phone({ VAULT_TEST_PULL: "1" });
  check("saved login reached the iPhone through sync", dump.includes(`ITEM Example | chrome-new@example.com | ${p1} | 0`));
  check("Chrome listed as a synced device", /DEVICE Chrome Chrome/.test(dump));

  await page.goto(site("login.html"));
  await page.fill("#u", "work@example.com"); await page.fill("#p", "brand-New-Secret-42");
  await page.click("button:has-text('Log in')"); await page.waitForURL(/welcome/);
  await bar.locator("#title", { hasText: "Update" }).waitFor({ timeout: 8000 });
  await sleep(600); await bar.locator("#save").click(); await sleep(2000);
  check("password update synced, old one kept in history", phone({ VAULT_TEST_PULL: "1" }).includes("ITEM Example work | work@example.com | brand-New-Secret-42 | 1"));

  await pop.reload(); await pop.waitForSelector("nav");
  await pop.click("footer button.caps"); await pop.waitForSelector("text=Unlock with iPhone");
  await pop.fill("input[type=password]", "wrong-password-123"); await pop.click(unlockBtn);
  await pop.waitForSelector("p.red", { timeout: 20000 });
  check("wrong master password refused", (await pop.textContent("p.red")).includes("Wrong"));
  await pop.fill("input[type=password]", "test-only-not-real-0"); await pop.click(unlockBtn);
  await pop.waitForSelector("nav", { timeout: 20000 }).then(() => check("unlocks with the master password", true), () => check("unlocks with the master password", false));

  await pop.click("footer button.caps"); await pop.click("text=Unlock with iPhone");
  await pop.click("text=Other ways to link");
  await pop.waitForSelector('[aria-label="Chrome check code"]');
  await pop.waitForSelector(".qr[data-link^='vault-link:']");
  const secondPhone = phone({ VAULT_TEST_LINK: await pop.getAttribute(".qr", "data-link"),
    VAULT_TEST_BROWSER_CODE: (await pop.textContent('[aria-label="Chrome check code"]')).match(/([0-9A-F]{4}(?:-[0-9A-F]{4}){3})/)?.[1] || "" });
  await pop.waitForSelector('input[aria-label="Code shown in Vault on iPhone"]', { timeout: 15000 });
  await pop.fill('input[aria-label="Code shown in Vault on iPhone"]', secondPhone.match(/LINKED ([0-9]{8})/)?.[1] || "");
  await pop.click("text=Confirm link");
  await pop.waitForSelector("nav", { timeout: 15000 }).then(() => check("unlocks again with the typed codes under Other ways to link", true), () => check("unlocks again with the typed codes under Other ways to link", false));

  await pop.click("nav >> text=Search"); await pop.fill("main input.field", "other"); await sleep(500);
  await pop.click(".row >> button[title='Copy password']");
  await pop.waitForSelector("text=Different site", { timeout: 5000 }).then(() => check("other-site password asks for master password", true), () => check("other-site password asks for master password", false));
} catch (e) { check("no unexpected error", false, String(e).slice(0, 300)); }

await ctx.close(); await web.close();
fs.rmSync(profile, { recursive: true, force: true });
fs.rmSync(testExt, { recursive: true, force: true });
phone({ VAULT_TEST_CLEANUP: "1" });
console.log(results.join("\n"));
process.exit(results.every((r) => r.startsWith("PASS")) ? 0 : 1);
