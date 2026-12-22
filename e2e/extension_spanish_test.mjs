// The browser extension in Spanish: with Chrome set to Spanish (no Vault app running), the popup, the
// save bar and the in-page fill button use Spanish words; the same pages in English stay English.
// Checks that every string the code asks for has a Spanish entry and keeps its {0} placeholders.
import { chromium } from "playwright-core";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const EXT = `${ROOT}/chrome-extension`;
const results = [];
const check = (n, ok, x = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${n}${x ? "  " + x : ""}`);

// 1. The table covers every string in the code.
const box = { navigator: { language: "es-ES" } };
vm.runInNewContext(fs.readFileSync(`${EXT}/i18n.js`, "utf8").replace("const ES =", "const ES = globalThis.ES ="), box);
const table = box.ES;
const used = new Set();
for (const f of ["popup.js", "menu.js", "savebar.js", "background.js", "common.js", "content.js"])
  for (const m of fs.readFileSync(`${EXT}/${f}`, "utf8").matchAll(/\bT\("((?:[^"\\]|\\.)*)"/g)) used.add(JSON.parse(`"${m[1]}"`));
const missing = [...used].filter((k) => !table[k]);
check(`every string the extension shows has Spanish (${used.size})`, missing.length === 0, missing.slice(0, 5).join(" | "));
const ph = (s) => (s.match(/\{\d\}/g) || []).sort().join();
const badPh = Object.entries(table).filter(([k, v]) => ph(k) !== ph(v));
check("placeholders kept in every Spanish string", badPh.length === 0, badPh.slice(0, 3).map(([k]) => k).join(" | "));
check("no em or en dashes in Spanish", !Object.values(table).some((v) => /[—–]/.test(v)));
const es = JSON.parse(fs.readFileSync(`${EXT}/_locales/es/messages.json`, "utf8"));
const man = JSON.parse(fs.readFileSync(`${EXT}/manifest.json`, "utf8"));
check("store name and description come from _locales (English and Spanish)", man.default_locale === "en" && man.description === "__MSG_extDescription__" && es.extDescription.message.includes("contraseñas"));

// 2. Real Chrome in Spanish and in English.
async function pageText(lang) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vault-es-profile-"));
  const ctx = await chromium.launchPersistentContext(profile, {
    executablePath: process.env.CFT, headless: false, locale: lang,
    args: ["--headless=new", `--lang=${lang}`, `--disable-extensions-except=${EXT}`, `--load-extension=${EXT}`, "--no-first-run"],
  });
  try {
    const sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent("serviceworker", { timeout: 10000 });
    const id = sw.url().split("/")[2];
    const p = await ctx.newPage();
    await p.goto(`chrome-extension://${id}/popup.html`);
    await p.waitForTimeout(2500);
    const popup = await p.evaluate(() => document.body.innerText);
    const uiLang = await p.evaluate(() => chrome.i18n.getUILanguage());
    await p.goto(`chrome-extension://${id}/savebar.html`);
    await p.waitForTimeout(800);
    const bar = await p.evaluate(() => document.body.innerText);
    const name = await sw.evaluate(() => chrome.runtime.getManifest().description);
    return { uiLang, popup, bar, name };
  } finally { await ctx.close(); fs.rmSync(profile, { recursive: true, force: true }); }
}
try {
  const s = await pageText("es");
  check("extension pages see Spanish", s.uiLang.startsWith("es"), s.uiLang);
  check("popup in Spanish", /Vault|Mac/.test(s.popup) && /(Abre|Conectar|Vincular|Sin conexión|Reintentar)/.test(s.popup), JSON.stringify(s.popup.slice(0, 120)));
  check("save bar in Spanish", /(Guardar|Ahora no|Nunca)/.test(s.bar), JSON.stringify(s.bar.slice(0, 80)));
  check("no English left in the popup's visible words", !/\b(Open Vault|Try again|Not connected|Link with)\b/.test(s.popup), JSON.stringify(s.popup.slice(0, 120)));
  const e = await pageText("en-US");
  check("same popup in English stays English", /(Open|Connect|Link|Try again|Not connected)/.test(e.popup) && !/(Abre|Conectar|Vincular)/.test(e.popup), JSON.stringify(e.popup.slice(0, 120)));
} catch (err) { check("Chrome ran", false, String(err).slice(0, 200)); }

for (const r of results) console.log(r);
process.exit(results.every((r) => r.startsWith("PASS")) ? 0 : 1);
