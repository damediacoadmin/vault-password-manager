// The Chrome extension clears a copied secret from the clipboard 60 seconds later, also after its
// popup has closed: an alarm in the background worker and a hidden offscreen page. No vault needed.
// Run: CFT="<Chrome for Testing binary>" node e2e/chrome_clipboard_test.mjs
import { chromium } from "playwright-core";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { createSecureSite } from "./https_site.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXT = `${ROOT}/chrome-extension`;
const results = [];
const check = (n, ok, x = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${n}${x ? "  " + x : ""}`);

const web = await createSecureSite(8768);
const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vault-profile-"));
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CFT, headless: false,
  args: ["--headless=new", `--disable-extensions-except=${EXT}`, `--load-extension=${EXT}`, "--host-resolver-rules=MAP *.test 127.0.0.1", "--ignore-certificate-errors", "--no-first-run"],
});
try {
  const sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker", { timeout: 10000 });
  const extId = sw.url().split("/")[2];
  const manifest = await sw.evaluate(() => chrome.runtime.getManifest());
  check("manifest asks only for alarms and offscreen on top of the old permissions",
    JSON.stringify(manifest.permissions) === JSON.stringify(["nativeMessaging", "storage", "clipboardWrite", "idle", "alarms", "offscreen"]), manifest.permissions.join(","));
  check("manifest description mentions iPhone linking", /iPhone/.test(manifest.description));

  const origin = "https://login.example.test:8768";
  await ctx.grantPermissions(["clipboard-read", "clipboard-write"], { origin });
  const page = await ctx.newPage();
  await page.goto(`${origin}/login.html`);
  await page.bringToFront();

  // The popup copies, tells the worker, and closes.
  const pop = await ctx.newPage();
  await pop.goto(`chrome-extension://${extId}/popup.html`);
  await pop.evaluate(() => chrome.runtime.sendMessage({ type: "clipboard-copied" }));
  await pop.close();
  const alarm = await sw.evaluate(() => chrome.alarms.get("vault-clear-clipboard"));
  const inSeconds = alarm ? (alarm.scheduledTime - Date.now()) / 1000 : -1;
  check("copying sets a 60 second alarm in the background", inSeconds > 50 && inSeconds <= 60, String(Math.round(inSeconds)));

  await page.evaluate(() => navigator.clipboard.writeText("synthetic-copied-secret"));
  check("test secret is on the clipboard", (await page.evaluate(() => navigator.clipboard.readText())) === "synthetic-copied-secret");
  // What the alarm runs, without waiting a minute.
  const r = await sw.evaluate(() => globalThis.vaultClipboard.clear());
  await page.bringToFront();
  const after = await page.evaluate(() => navigator.clipboard.readText());
  check("the alarm empties the clipboard with the popup closed", r?.ok === true && after === "", JSON.stringify({ r, after }));
  const left = await sw.evaluate(() => chrome.runtime.getContexts({ contextTypes: ["OFFSCREEN_DOCUMENT"] }));
  check("the hidden page is closed again", left.length === 0, String(left.length));
} catch (e) { check("no unexpected error", false, String(e).slice(0, 300)); }

await ctx.close(); await web.close();
fs.rmSync(profile, { recursive: true, force: true });
console.log(results.join("\n"));
process.exit(results.every((r) => r.startsWith("PASS")) ? 0 : 1);
