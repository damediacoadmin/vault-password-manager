// End-to-end test of fill_login: an AI assistant (vault-mcp) asks Vault on the Mac to fill a login,
// the owner approves (test stand-in), and the Chrome extension fills it into the open tab. The AI's
// answer must never contain the password or a one-time code. Throwaway test vault only.
// Run: VAULT_TEST_MODE=1 CFT="<Chrome for Testing binary>" node e2e/ai_fill_chrome_test.mjs
import { chromium } from "playwright-core";
import { spawn } from "node:child_process";
import readline from "node:readline";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { fileURLToPath } from "node:url";
import { createSecureSite } from "./https_site.mjs";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXT = `${ROOT}/chrome-extension`;
const PROD = `${ROOT}/build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS`;
const CFT = process.env.CFT;
const SOCK = path.join(os.homedir(), "Library/Application Support/Vault/Test/browser.sock");
const HOSTFILE = path.join(os.homedir(), "Library/Application Support/Google/Chrome for Testing/NativeMessagingHosts/com.damediaco.vault.json");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (n, ok, x = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${n}${x ? "  " + x : ""}`);
const SECRETS = ["harbor-Tangle-7-velvet-Orbit", "quartz-Ember-3-saddle-river", "Password:", "One-time code"];
const noSecret = (t) => !SECRETS.some((s) => t.includes(s)) && !/\b\d{6}\b/.test(t);

// A minimal MCP client, like Claude Code.
function agent() {
  const p = spawn(`${PROD}/vault-mcp`, [], { env: { ...process.env, VAULT_TEST_MODE: "1" }, stdio: ["pipe", "pipe", "ignore"] });
  const lines = readline.createInterface({ input: p.stdout });
  const queue = [];
  lines.on("line", (l) => queue.shift()?.(JSON.parse(l)));
  let n = 0;
  const call = (method, params) => new Promise((resolve) => { queue.push(resolve); p.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: ++n, method, params }) + "\n"); });
  return {
    init: () => call("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "claude-code", version: "1" } }),
    fill: async (site) => { const r = (await call("tools/call", { name: "fill_login", arguments: { site, reason: "test" } })).result; return { err: r.isError, text: r.content[0].text }; },
    close: () => p.kill(),
  };
}

const web = await createSecureSite(8766);
try { fs.unlinkSync(SOCK); } catch {}
const app = spawn(`${PROD}/Vault`, [], { env: { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_APPROVE: "1", VAULT_TEST_AI_ENABLED: "1", VAULT_TEST_AI_ANSWER: "once" }, stdio: "ignore" });
for (let i = 0; i < 40 && !fs.existsSync(SOCK); i++) await sleep(250);
check("test Vault app started", fs.existsSync(SOCK));

const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vault-profile-"));
fs.mkdirSync(`${profile}/NativeMessagingHosts`, { recursive: true });
fs.copyFileSync(HOSTFILE, `${profile}/NativeMessagingHosts/com.damediaco.vault.json`);
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: CFT, headless: false, viewport: { width: 1100, height: 760 },
  args: ["--headless=new", `--disable-extensions-except=${EXT}`, `--load-extension=${EXT}`, "--host-resolver-rules=MAP *.test 127.0.0.1", "--ignore-certificate-errors", "--no-first-run"],
});
const sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker", { timeout: 10000 });
const extId = sw.url().split("/")[2];
const site = (p, host = "login.example.test") => `https://${host}:8766/${p}`;
const a = agent();

try {
  const pop = await ctx.newPage();
  await pop.goto(`chrome-extension://${extId}/popup.html`);
  await pop.click("text=Use Vault on this Mac instead");
  await pop.click("text=Connect to Vault on this Mac");
  await pop.waitForSelector("nav", { timeout: 10000 });
  await pop.close();
  await sleep(1500);   // the extension starts waiting for AI fill requests once paired

  await a.init();
  const page = await ctx.newPage();
  await page.goto(site("login.html"));
  await page.bringToFront();
  let r = await a.fill("login.example.test");
  await sleep(500);
  check("fill_login fills the open tab", !r.err && (await page.inputValue("#u")) === "dave@example.com" && (await page.inputValue("#p")) === "harbor-Tangle-7-velvet-Orbit", r.text);
  check("the AI's answer holds no password or code", noSecret(r.text), r.text);

  await page.goto(site("login.html", "other.test"));
  await page.bringToFront();
  r = await a.fill("login.example.test");
  await sleep(500);
  check("fill_login refuses when the open tab is another site", r.err && /other\.test/.test(r.text) && (await page.inputValue("#p")) === "", r.text);
  check("the refusal holds no password or code", noSecret(r.text), r.text);
} catch (e) { check("no unexpected error", false, String(e).slice(0, 300)); }

a.close();
await ctx.close(); app.kill(); await web.close();
fs.rmSync(profile, { recursive: true, force: true });
console.log(results.join("\n"));
process.exit(results.every((r) => r.startsWith("PASS")) ? 0 : 1);
