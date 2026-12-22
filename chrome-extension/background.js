// Vault for Chrome: background worker.
// Holds no passwords. It relays requests to the Vault Mac app through the signed native helper,
// always using the page address Chrome reports for the asking frame (never one a page supplies).

import "./i18n.js";
import * as Local from "./local.js";

const HOST = "com.damediaco.vault";

// Two ways to reach the vault: linked to the iPhone (Chrome keeps its own encrypted copy) or
// through the Vault app on this Mac. Linking to the iPhone takes over once done.
async function mode() { return (await chrome.storage.local.get("mode")).mode || "mac"; }

chrome.idle?.onStateChanged.addListener((s) => { if (s === "locked") Local.lock(); });

// An unpacked extension picks up new code from disk on its own, but not a new manifest. If the
// manifest on disk is newer than the one Chrome loaded, reload once so new permissions apply.
fetch(chrome.runtime.getURL("manifest.json")).then((r) => r.json()).then((disk) => {
  if (disk.version !== chrome.runtime.getManifest().version) chrome.runtime.reload();
}).catch(() => {});
let port = null;
let nextId = 1;
const waiting = new Map();

function connect() {
  if (port) return port;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener((msg) => {
    const done = waiting.get(msg.rid);
    if (done) { waiting.delete(msg.rid); done(msg); }
  });
  port.onDisconnect.addListener(() => {
    const err = chrome.runtime.lastError?.message || "";
    port = null;
    for (const [, done] of waiting) done({ ok: false, code: "nohelper", error: helperError(err) });
    waiting.clear();
  });
  return port;
}

function helperError(err) {
  if (/not found|forbidden/i.test(err)) return T("Open Vault on your Mac once so {0} can find it.", Local.BROWSER);
  return T("Lost the connection to Vault. Try again.");
}

async function identity() {
  let { client, key } = await chrome.storage.local.get(["client", "key"]);
  if (!client || !key) {
    client = hex(crypto.getRandomValues(new Uint8Array(16)));
    key = b64url(crypto.getRandomValues(new Uint8Array(32)));
    await chrome.storage.local.set({ client, key });
  }
  return { client, key };
}

async function vault(cmd, extra = {}, timeoutMs = 150000) {
  if ((await mode()) === "phone") return Local.command(cmd, extra);
  const id = await identity();
  return new Promise((resolve) => {
    const rid = nextId++;
    const timer = setTimeout(() => { waiting.delete(rid); resolve({ ok: false, code: "timeout", error: T("Vault did not answer.") }); }, timeoutMs);
    waiting.set(rid, (m) => { clearTimeout(timer); resolve(m); });
    const msg = { rid, cmd, client: id.client, key: id.key, ...extra };
    // Safari: one native message per request, answered by Vault's Safari extension inside the app.
    if (Local.BROWSER === "Safari") {
      chrome.runtime.sendNativeMessage("com.damediaco.vault.mac", msg)
        .then((m) => waiting.get(rid)?.(m || { ok: false, code: "nohelper", error: helperError("") }))
        .catch((e) => waiting.get(rid)?.({ ok: false, code: "nohelper", error: helperError(String(e)) }))
        .finally(() => waiting.delete(rid));
      return;
    }
    try { connect().postMessage(msg); }
    catch (e) { clearTimeout(timer); waiting.delete(rid); resolve({ ok: false, code: "nohelper", error: helperError(String(e)) }); }
  });
}

// ---------- per-tab memory (session storage, cleared when Chrome quits) ----------

const LAST_PICK_MS = 3 * 60 * 1000;
const SAVE_OFFER_MS = 90 * 1000;
// In-page menu tokens live in session storage so they survive the worker restarting.
const menus = {
  async get(t) { const k = "menu_" + t; const m = (await chrome.storage.session.get(k))[k]; return m && Date.now() - m.at < 600000 ? m : null; },
  async set(t, v) { await chrome.storage.session.set({ ["menu_" + t]: v }); },
};

async function tabMemo(tabId) {
  const k = "tab" + tabId;
  return (await chrome.storage.session.get(k))[k] || {};
}
// One update at a time, so two quick updates (a sign-in noticed while the page starts to navigate)
// never overwrite each other.
let memoQueue = Promise.resolve();
function setTabMemo(tabId, patch) {
  const run = memoQueue.then(async () => {
    const k = "tab" + tabId;
    const cur = (await chrome.storage.session.get(k))[k] || {};
    await chrome.storage.session.set({ [k]: { ...cur, ...patch } });
  });
  memoQueue = run.catch(() => {});
  return run;
}
chrome.tabs.onRemoved.addListener((tabId) => chrome.storage.session.remove("tab" + tabId));
// Without the "tabs" permission Chrome hides tab addresses. The top frame of each page reports in
// when it loads (Chrome supplies its address, not the page), and a new navigation forgets it.
chrome.tabs.onUpdated?.addListener((tabId, info) => { if (info.status === "loading") setTabMemo(tabId, { top: null, focusFrame: null }); });
async function withURL(tab) {
  if (tab && !tab.url) { const top = (await tabMemo(tab.id)).top; if (top) tab.url = top; }
  return tab;
}

function siteKey(host) { return (host || "").replace(/^www\./, ""); }
function hostOf(url) { try { return new URL(url).hostname.replace(/^www\./, ""); } catch { return ""; } }
function secureURL(url) { try { return new URL(url).protocol === "https:"; } catch { return false; } }

// ---------- filling ----------

async function fillInto(tabId, frameId, url, id, only, master, ticket) {
  if (!secureURL(url)) return { ok: false, error: T("Vault fills saved logins only on secure websites.") };
  const r = await vault("fill", { id, url, ...(master ? { master } : {}), ...(ticket ? { ticket } : {}) });
  if (!r.ok) return r;
  const payload = { type: "vault-fill", username: r.username, password: r.password, code: r.code, only };
  const placed = await chrome.tabs.sendMessage(tabId, payload, { frameId }).catch(() => null);
  if (ticket && !placed?.password && !placed?.user) return { ok: false, error: T("The open tab has no sign-in form to fill.") };
  if (!only && r.password) await setTabMemo(tabId, { lastPick: { id, base: siteKey(hostOf(url)), at: Date.now() } });
  if (only === "username") await setTabMemo(tabId, { lastPick: { id, base: siteKey(hostOf(url)), at: Date.now() } });
  if (r.code) await setTabMemo(tabId, { code: { id, base: siteKey(hostOf(url)), at: Date.now() } });
  return { ok: true, filled: true };
}

async function generateInto(tabId, frameId, url) {
  const opts = (await chrome.storage.local.get("gen")).gen || {};
  const r = await vault("generate", opts);
  if (!r.ok) return r;
  await chrome.tabs.sendMessage(tabId, { type: "vault-generated", password: r.password }, { frameId }).catch(() => {});
  return { ok: true };
}

// ---------- clipboard ----------
// A copied password or code is cleared 60 seconds later. The popup is usually closed by then, so
// an alarm wakes this worker, which opens a hidden offscreen page to empty the clipboard. Chrome
// gives extensions no way to read what is there without the clipboardRead permission (which shows
// a warning), so it is emptied whatever it holds by then.
const CLIP_ALARM = "vault-clear-clipboard";
const CLIP_SECONDS = 60;
async function clipboardCopied() {
  await chrome.alarms.create(CLIP_ALARM, { when: Date.now() + CLIP_SECONDS * 1000 });
}
async function clearClipboard() {
  // Firefox and Safari run this as a background page with its own document: empty it directly.
  if (!chrome.offscreen && typeof document !== "undefined") {
    const blank = (e) => { e.clipboardData.setData("text/plain", ""); e.preventDefault(); };
    document.addEventListener("copy", blank, { once: true });
    const ok = document.execCommand("copy");
    document.removeEventListener("copy", blank);
    return { ok };
  }
  const url = chrome.runtime.getURL("offscreen.html");
  const open = (await chrome.runtime.getContexts?.({ contextTypes: ["OFFSCREEN_DOCUMENT"], documentUrls: [url] }))?.length;
  if (!open) await chrome.offscreen.createDocument({ url, reasons: ["CLIPBOARD"], justification: T("Clear a copied password from the clipboard.") });
  try { return await chrome.runtime.sendMessage({ type: "offscreen-clear-clipboard" }); }
  finally { await chrome.offscreen.closeDocument().catch(() => {}); }
}
chrome.alarms?.onAlarm.addListener((a) => { if (a.name === CLIP_ALARM) clearClipboard().catch(() => {}); });
// For automated tests (Chrome for Testing): the same steps the alarm runs.
globalThis.vaultClipboard = { copied: clipboardCopied, clear: clearClipboard };

// ---------- AI fill (Mac mode) ----------
// When the owner approves an AI assistant's fill_login on the Mac, Vault answers this long wait with
// a one-time ticket for one login and one site. We fill it into the open tab only if that tab is the
// login's own https site (the Mac checks again), then report back just "filled" or why not.

let aiListening = false;
let aiStoppedAt = 0;
async function aiListen(force = false) {
  if (aiListening || (!force && Date.now() - aiStoppedAt < 60000)) return;
  aiListening = true;
  try {
    while ((await mode()) === "mac") {
      const r = await vault("ai-wait", {}, 40000);
      if (r.ok && r.fill) { await aiFill(r); continue; }
      if (r.ok) continue;
      if (r.code !== "timeout") break;   // not paired, turned off, or Vault is not running
    }
  } finally { aiListening = false; aiStoppedAt = Date.now(); }
}

async function aiFill(r) {
  const done = (res) => vault("ai-done", { ticket: r.fill, ok: res.ok ? "1" : "0", error: res.ok ? "" : String(res.error || "") }, 8000);
  let tab = await withURL((await chrome.tabs.query({ active: true, lastFocusedWindow: true }))[0]);
  if (!tab?.url || !/^https?:/.test(tab.url)) {
    // No focused browser window (for example Chrome is in the background): use the one website showing.
    const all = await Promise.all((await chrome.tabs.query({ active: true })).map(withURL));
    const shown = all.filter((t) => /^https?:/.test(t.url || ""));
    if (shown.length === 1) tab = shown[0];
  }
  if (!tab?.url || !/^https?:/.test(tab.url)) return done({ ok: false, error: T("No website is open in {0}.", Local.BROWSER) });
  const frame = (await tabMemo(tab.id)).focusFrame;
  const target = frame && frame.at > Date.now() - 5 * 60 * 1000 ? frame : { frameId: 0, url: tab.url };
  if (!secureURL(target.url)) return done({ ok: false, error: "The open tab is not a secure (https) page." });
  return done(await fillInto(tab.id, target.frameId, target.url, r.id, undefined, undefined, r.fill));
}

chrome.runtime.onStartup?.addListener(() => aiListen(true));
aiListen(true);

// ---------- messages ----------

chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  handle(msg, sender).then(reply, (e) => reply({ ok: false, error: String(e) }));
  return true;
});

async function handle(msg, sender) {
  aiListen();
  const fromExtensionPage = sender.id === chrome.runtime.id && sender.url?.startsWith(chrome.runtime.getURL(""));
  const tabId = sender.tab?.id;

  switch (msg.type) {
    // ----- content scripts (page frames). The address is Chrome's, not the page's. -----
    case "page-logins": {
      if (!sender.tab || fromExtensionPage) return { ok: false };
      const r = await vault("logins", { url: sender.url }, 8000);
      if (!r.ok) return { ok: false, code: r.code };
      const memo = await tabMemo(tabId);
      const base = siteKey(hostOf(sender.url));
      const lp = memo.lastPick && memo.lastPick.base === base && Date.now() - memo.lastPick.at < LAST_PICK_MS ? memo.lastPick.id : null;
      const cd = memo.code && memo.code.base === base && Date.now() - memo.code.at < LAST_PICK_MS ? memo.code.id : null;
      return { ok: true, count: r.logins.length, lastPick: lp, codeFor: cd };
    }
    case "open-menu": {
      if (!sender.tab || fromExtensionPage) return { ok: false };
      const token = b64url(crypto.getRandomValues(new Uint8Array(18)));
      await menus.set(token, { tabId, frameId: sender.frameId, url: sender.url, mode: msg.mode, at: Date.now() });
      return { ok: true, token };
    }
    case "captured": {
      if (!sender.tab || fromExtensionPage) return { ok: false };
      const host = hostOf(sender.url);
      const { never = [] } = await chrome.storage.local.get("never");
      if (!host || never.includes(siteKey(host))) return { ok: true };
      let username = msg.username || "";
      if (!username) {
        const t = (await tabMemo(tabId)).typedUser;
        if (t && t.base === siteKey(host) && Date.now() - t.at < LAST_PICK_MS) username = t.value;
      }
      msg.username = username;
      const r = await vault("check", { url: sender.url, username, password: msg.password || "" }, 8000);
      if (!r.ok || (r.status !== "new" && r.status !== "update")) return { ok: true };
      await setTabMemo(tabId, { offer: { status: r.status, id: r.id || "", title: r.title, host, url: sender.url,
        username: msg.username || "", password: msg.password, at: Date.now() } });
      await chrome.tabs.sendMessage(tabId, { type: "vault-offer" }, { frameId: 0 }).catch(() => {});
      return { ok: true };
    }
    case "focus-frame": {
      if (!sender.tab || fromExtensionPage) return { ok: false };
      await setTabMemo(tabId, { focusFrame: { frameId: sender.frameId, url: sender.url, at: Date.now() } });
      return { ok: true };
    }
    case "typed-user": {
      if (!sender.tab || fromExtensionPage || !msg.username) return { ok: false };
      await setTabMemo(tabId, { typedUser: { value: String(msg.username).slice(0, 200), base: siteKey(hostOf(sender.url)), at: Date.now() } });
      return { ok: true };
    }
    case "offer-pending": {
      if (!sender.tab || sender.frameId !== 0) return { ok: false };
      await setTabMemo(tabId, { top: sender.url });
      const memo = await tabMemo(tabId);
      return { ok: !!(memo.offer && Date.now() - memo.offer.at < SAVE_OFFER_MS) };
    }

    // ----- extension pages only (popup, in-page menu, save bar) -----
    default:
      if (!fromExtensionPage) return { ok: false, error: T("Not allowed.") };
      return handleUI(msg, sender);
  }
}

async function activeTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  return withURL(tab);
}

async function handleUI(msg, sender) {
  switch (msg.type) {
    case "status": { const r = await vault("status", {}, 8000); return { ...r, mode: await mode() }; }
    case "clipboard-copied": await clipboardCopied(); return { ok: true };
    case "link-start": return Local.linkStart();
    case "link-poll": return Local.linkPoll();
    case "link-confirm": return Local.linkConfirm(msg.code || "");
    case "link2-start": return Local.link2Start(msg.name || Local.BROWSER);
    case "link2-poll": return Local.link2Poll();
    case "link2-match": return Local.link2Match();
    case "link2-cancel": return Local.link2Cancel();
    case "unlink": return Local.unlink();
    case "use-mac": await chrome.storage.local.set({ mode: "mac" }); aiListen(true); return { ok: true };
    case "pair-code": { const id = await identity(); return { ok: true, code: await pairCode(id.client, id.key) }; }
    case "pair": { const r = await vault("pair", { name: msg.name || Local.BROWSER }); if (r.ok) aiListen(true); return r; }
    case "unlock": return vault("unlock", { master: msg.master || "" }, 60000);
    case "lock": return vault("lock");
    case "search": return vault("search", { q: msg.q || "" }, 8000);
    case "code": return vault("code", { id: msg.id, active: true }, 8000);
    case "generate": {
      if (msg.options) await chrome.storage.local.set({ gen: msg.options });
      return vault("generate", { ...(msg.options || {}), remember: msg.remember ? "1" : "0" }, 8000);
    }

    // Popup: logins for the page in the active tab, and actions on it.
    case "tab-logins": {
      const tab = await activeTab();
      if (!tab?.url || !/^https?:/.test(tab.url)) return { ok: true, host: "", logins: [], usernames: [] };
      return vault("logins", { url: tab.url }, 8000);
    }
    case "tab-fill": {
      const tab = await activeTab();
      if (!tab?.url || !/^https?:/.test(tab.url)) return { ok: false, error: T("Open a website first.") };
      const frame = (await tabMemo(tab.id)).focusFrame;
      const target = frame && frame.at > Date.now() - 5 * 60 * 1000 ? frame : { frameId: 0, url: tab.url };
      return fillInto(tab.id, target.frameId, target.url, msg.id, undefined, msg.master);
    }
    case "copy-secret": {
      const tab = await activeTab();
      const r = await vault("fill", { id: msg.id, url: tab?.url || "", purpose: "copy", ...(msg.master ? { master: msg.master } : {}) });
      if (!r.ok) return r;
      return { ok: true, value: msg.field === "username" ? r.username : msg.field === "code" ? r.code : r.password };
    }

    case "tab-generated": {
      const tab = await activeTab();
      if (!tab?.url || !/^https?:/.test(tab.url)) return { ok: false, error: T("Open a website first.") };
      const frame = (await tabMemo(tab.id)).focusFrame;
      const target = frame && frame.at > Date.now() - 5 * 60 * 1000 ? frame : { frameId: 0 };
      await chrome.tabs.sendMessage(tab.id, { type: "vault-generated", password: msg.password }, { frameId: target.frameId }).catch(() => {});
      return { ok: true };
    }

    // In-page menu (extension iframe). It knows only its token.
    case "menu-data": {
      const m = await menus.get(msg.token);
      if (!m) return { ok: false, code: "expired" };
      const [r, memo] = await Promise.all([vault("logins", { url: m.url }, 8000), tabMemo(m.tabId)]);
      if (!r.ok) return r;
      await setTabMemo(m.tabId, { focusFrame: { frameId: m.frameId, url: m.url, at: Date.now() } });
      const base = siteKey(hostOf(m.url));
      const lp = memo.lastPick && memo.lastPick.base === base && Date.now() - memo.lastPick.at < LAST_PICK_MS ? memo.lastPick.id : null;
      let code = null;
      if (m.mode === "otp" && memo.code && memo.code.base === base && Date.now() - memo.code.at < LAST_PICK_MS) {
        const item = r.logins.find((l) => l.id === memo.code.id);
        const c = item ? await vault("code", { id: memo.code.id, url: m.url }, 8000) : { ok: false };
        if (c.ok) code = { id: memo.code.id, code: c.code, seconds: c.seconds, title: item?.title || "", username: item?.username || "" };
      }
      return { ok: true, mode: m.mode, host: r.host, logins: r.logins, lastPick: lp, code };
    }
    case "menu-fill": {
      const m = await menus.get(msg.token);
      if (!m) return { ok: false, code: "expired" };
      return fillInto(m.tabId, m.frameId, m.url, msg.id, msg.only);
    }
    case "menu-code": {
      const m = await menus.get(msg.token);
      if (!m) return { ok: false, code: "expired" };
      if (!secureURL(m.url)) return { ok: false, code: "denied" };
      const list = await vault("logins", { url: m.url }, 8000);
      if (!list.ok || !list.logins.some((l) => l.id === msg.id)) return { ok: false, code: "denied" };
      const c = await vault("code", { id: msg.id, url: m.url }, 8000);
      if (c.ok) await chrome.tabs.sendMessage(m.tabId, { type: "vault-fill", code: c.code, only: "code" }, { frameId: m.frameId }).catch(() => {});
      return c;
    }
    case "menu-generate": {
      const m = await menus.get(msg.token);
      if (!m) return { ok: false, code: "expired" };
      return generateInto(m.tabId, m.frameId, m.url);
    }
    case "menu-close": {
      const m = await menus.get(msg.token);
      if (m) await chrome.tabs.sendMessage(m.tabId, { type: "vault-menu-close" }, { frameId: m.frameId }).catch(() => {});
      return { ok: true };
    }

    // Save bar (extension iframe in the top frame of the tab).
    case "offer-data": {
      const memo = await tabMemo(sender.tab.id);
      const o = memo.offer;
      if (!o || Date.now() - o.at > SAVE_OFFER_MS) return { ok: false };
      const { usernames = [] } = await vault("logins", { url: o.url }, 8000);
      return { ok: true, status: o.status, title: o.title, host: o.host, username: o.username, usernames };
    }
    case "offer-answer": {
      const tabId = sender.tab.id;
      const memo = await tabMemo(tabId);
      const o = memo.offer;
      const close = async () => {
        await setTabMemo(tabId, { offer: null });
        chrome.tabs.sendMessage(tabId, { type: "vault-offer-close" }, { frameId: 0 }).catch(() => {});
      };
      if (!o) { await close(); return { ok: false }; }
      if (msg.answer === "never") {
        const { never = [] } = await chrome.storage.local.get("never");
        never.push(siteKey(o.host));
        await chrome.storage.local.set({ never: [...new Set(never)] });
        await close();
        return { ok: true };
      }
      if (msg.answer !== "save") { await close(); return { ok: true }; }
      // Keep the offer and the bar until Vault has really saved it, so a failure can be retried.
      const r = await vault("save", { url: o.url, id: o.status === "update" ? o.id : "", username: msg.username ?? o.username,
        password: o.password, title: msg.title || o.title });
      if (r.ok) await close();
      else await setTabMemo(tabId, { offer: { ...o, at: Date.now() } });
      return r.ok ? r : { ok: false, error: r.error || T("Could not save. Is Vault unlocked?") };
    }
  }
  return { ok: false, error: T("Unknown request.") };
}

// ---------- helpers ----------

function hex(b) { return [...b].map((x) => x.toString(16).padStart(2, "0")).join(""); }
function b64url(b) { return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, ""); }

// Same six digits the Mac app shows: SHA-256("vault-pair|client|key"), first 4 bytes mod 1,000,000.
async function pairCode(client, key) {
  const d = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`vault-pair|${client}|${key}`)));
  const n = ((d[0] << 24) >>> 0) + (d[1] << 16) + (d[2] << 8) + d[3];
  const s = String(n % 1000000).padStart(6, "0");
  return s.slice(0, 3) + " " + s.slice(3);
}
