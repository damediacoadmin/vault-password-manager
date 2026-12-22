// The Vault toolbar popup: logins for this site, search, and the password generator.
const app = $("#app");
let tab = "site";
let timers = [];

function setState(text, on) { $("#state").textContent = text; $("#dot").classList.toggle("on", !!on); }
function clearTimers() { timers.forEach(clearInterval); timers = []; }

let currentMode = "mac";

async function start() {
  const s = await send({ type: "status" });
  currentMode = s.mode || "mac";
  if (s.ok && s.state === "unlocked") return main();
  if (currentMode === "phone") return s.code === "unpaired" ? connect() : lockedPhone(s.error);
  if (s.ok && s.state === "locked") return locked();
  switch (s.code) {
    case "locked": return locked();
    case "disabled": return message(T("{0} is turned off", BROWSER), T("Turn on “Allow the browser extension” in Vault on your Mac, under Browsers, or link with your iPhone instead."));
    case "empty": return message(T("Set up Vault first"), T("Open Vault on your Mac and create or join your vault."));
    default: return connect();
  }
}

function message(title, body) {
  setState(T("Offline"));
  app.replaceChildren(h("main", {}, h("div", { class: "hero" }, h("h1", {}, title), h("p", {}, body),
    h("button", { class: "btn primary", onclick: () => qrScreen("link") }, T("Link with iPhone")),
    h("button", { class: "btn", style: "margin-top:8px", onclick: start }, T("Try again")))));
}

// First run: link to the iPhone (recommended) or use the Vault app on this Mac.
function connect(note) {
  setState(T("Not connected"));
  app.replaceChildren(h("main", {}, h("div", { class: "hero" },
    h("h1", {}, T("Connect {0}", BROWSER)),
    h("p", {}, T("Scan a QR code with Vault on your iPhone. {0} gets its own end-to-end encrypted copy of your logins that stays in sync.", BROWSER)),
    h("button", { class: "btn primary", onclick: () => qrScreen("link") }, T("Link with iPhone")),
    h("button", { class: "btn", style: "margin-top:8px", onclick: macPair }, T("Use Vault on this Mac instead")),
    note ? h("p", { class: "muted", style: "margin:12px 0 0;font-size:12px" }, note) : null)));
}

// Shows the QR code. The iPhone scans it, both show the same 6-digit number, and the user clicks
// They Match here and approves with Face ID on the iPhone. Nothing is typed.
async function qrScreen(purpose) {
  setState(purpose === "unlock" ? T("Locked") : T("Linking"));
  clearTimers();
  await send({ type: "link2-cancel" });
  const box = h("div", { class: "qr", role: "img", "aria-label": T("QR code to scan with Vault on your iPhone") });
  const number = h("p", { hidden: true, style: "margin:14px 0 0;color:var(--amber);font:600 34px/1.1 \"Plex Mono\", ui-monospace, monospace;letter-spacing:4px", "aria-label": T("Match number") });
  const note = h("p", { class: "mid", style: "margin:12px 0 0;font-size:13px", "aria-live": "polite" }, T("Waiting for your iPhone…"));
  const match = h("button", { class: "btn primary", hidden: true, style: "margin-top:12px" }, T("They Match"));
  const back = h("button", { class: "btn", style: "margin-top:8px", onclick: async () => { clearTimers(); await send({ type: "link2-cancel" }); start(); } }, T("Cancel"));
  const other = h("button", { class: "caps plain", style: "margin-top:14px", onclick: async () => { clearTimers(); await send({ type: "link2-cancel" }); typedQrScreen(purpose); } }, T("Other ways to link"));
  const title = h("h1", {}, purpose === "unlock" ? T("Unlock with iPhone") : T("Scan with your iPhone"));
  const intro = h("p", {}, T("On your iPhone open Vault, go to Settings, tap Link a Mac or Browser, and scan this code. Nothing to type."));
  app.replaceChildren(h("main", {}, h("div", { class: "hero" }, title, intro, box, number, note, match, back, other)));
  const r = await send({ type: "link2-start", name: browserName() });
  if (!r.ok) { note.textContent = T(r.error) || T("Could not make a code."); note.className = "red"; return; }
  drawQR(box, r.text);
  match.onclick = async () => {
    match.disabled = true;
    await send({ type: "link2-match" });
    note.textContent = T("Now tap They Match on your iPhone and use Face ID.");
  };
  let busy = false;
  timers.push(setInterval(async () => {
    if (busy) return; busy = true;
    const p = await send({ type: "link2-poll" });
    busy = false;
    if (p.ok) { clearTimers(); currentMode = "phone"; tab = "site"; return main(); }
    if (p.code === "connected") { box.hidden = true; other.hidden = true; note.textContent = T("Connecting to {0}…", p.from || "your iPhone"); return; }
    if (p.code === "compare" || p.code === "waitingForPhone") {
      box.hidden = true; other.hidden = true;
      title.textContent = T("Linking from {0}", p.from || "iPhone");
      intro.textContent = T("Check that your iPhone shows the same number. Click They Match only if it does. Nothing is saved in {0} until you do.", BROWSER);
      number.hidden = false; number.textContent = p.number;
      if (p.code === "compare") { match.hidden = false; if (!match.disabled) note.textContent = ""; }
      else { match.hidden = true; note.textContent = T("Now tap They Match on your iPhone and use Face ID."); }
      return;
    }
    if (p.code === "expired") { clearTimers(); return qrScreen(purpose); }
    if (p.code === "error") {
      clearTimers(); match.hidden = true; number.hidden = true;
      note.textContent = T(p.error); note.className = "red"; back.textContent = T("Try again"); back.onclick = () => qrScreen(purpose);
    }
  }, 1000));
}

// The older typed-code link, under Other ways to link: a 16-character check code typed on the
// iPhone, then the iPhone's 8-digit code typed here.
async function typedQrScreen(purpose) {
  setState(purpose === "unlock" ? T("Locked") : T("Linking"));
  clearTimers();
  const box = h("div", { class: "qr", role: "img", "aria-label": T("QR code to scan with Vault on your iPhone") });
  const browserCode = h("p", { class: "mid", style: "margin:10px 0 0;font-size:15px", "aria-label": T("{0} check code", BROWSER) });
  const note = h("p", { class: "mid", style: "margin:12px 0 0;font-size:13px", "aria-live": "polite" }, T("Waiting for your iPhone…"));
  const back = h("button", { class: "btn", style: "margin-top:12px", onclick: () => { clearTimers(); qrScreen(purpose); } }, T("Back"));
  app.replaceChildren(h("main", {}, h("div", { class: "hero" },
    h("h1", {}, T("Link with typed codes")),
    h("p", {}, T("On your iPhone open Vault, go to Settings, tap Link a Mac or Browser, and scan this code.")),
    box, browserCode, note, back)));
  const r = await send({ type: "link-start" });
  if (!r.ok) { note.textContent = T(r.error) || T("Could not make a code."); note.className = "red"; return; }
  drawQR(box, r.text);
  browserCode.textContent = T("Type this check code on your iPhone before Face ID: {0}", r.browserCode);
  let busy = false;
  timers.push(setInterval(async () => {
    if (busy) return; busy = true;
    const p = await send({ type: "link-poll" });
    busy = false;
    if (p.ok) { clearTimers(); currentMode = "phone"; tab = "site"; return main(); }
    if (p.code === "confirm") {
      clearTimers();
      box.hidden = true;
      browserCode.hidden = true;
      note.textContent = T("Enter the 8-digit code shown in Vault on your iPhone. If Vault did not show a code, cancel and scan a new QR code.");
      const code = h("input", { class: "field", type: "text", inputmode: "numeric", autocomplete: "one-time-code",
        maxlength: "8", placeholder: T("Code from iPhone"), "aria-label": T("Code shown in Vault on iPhone") });
      const confirm = h("button", { class: "btn primary", style: "margin-top:12px" }, T("Confirm link"));
      confirm.onclick = async () => {
        confirm.disabled = true;
        const result = await send({ type: "link-confirm", code: code.value });
        if (result.ok) { currentMode = "phone"; tab = "site"; return main(); }
        note.textContent = T(result.error) || T("Could not confirm. Scan a new QR code.");
        note.className = "red";
        back.textContent = T("Scan a new QR code");
        back.onclick = () => typedQrScreen(purpose);
      };
      note.after(code, confirm);
      code.focus();
      return;
    }
    if (p.code === "expired") { clearTimers(); return typedQrScreen(purpose); }
    if (p.code === "error") { clearTimers(); note.textContent = T(p.error); note.className = "red"; back.textContent = T("Try again"); back.onclick = () => typedQrScreen(purpose); }
  }, 1500));
}

function drawQR(el, text) {
  const q = qrcode(0, "M");
  q.addData(text); q.make();
  const n = q.getModuleCount(), quiet = 3, size = n + quiet * 2;
  let path = "";
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) if (q.isDark(y, x)) path += `M${x + quiet} ${y + quiet}h1v1h-1z`;
  el.innerHTML = `<svg viewBox="0 0 ${size} ${size}" shape-rendering="crispEdges" width="100%" height="100%"><rect width="${size}" height="${size}" fill="#fff"/><path d="${path}" fill="#0B0C0E"/></svg>`;
  el.dataset.link = text;
}

async function macPair() {
  await send({ type: "use-mac" });
  setState(T("Not connected"));
  const { code } = await send({ type: "pair-code" });
  const btn = h("button", { class: "btn primary" }, T("Connect to Vault on this Mac"));
  const note = h("p", { class: "mid", style: "margin:12px 0 0;font-size:13px" }, T("Vault on your Mac will show the same code. Check it matches, click Connect, then use Touch ID."));
  btn.onclick = async () => {
    btn.disabled = true; btn.textContent = T("Waiting for your Mac…");
    const r = await send({ type: "pair", name: browserName() });
    if (r.ok) return start();
    btn.disabled = false; btn.textContent = T("Try again");
    note.textContent = T(r.error) || T("Not connected."); note.className = "red";
  };
  app.replaceChildren(h("main", {}, h("div", { class: "hero" },
    h("h1", {}, T("Use Vault on this Mac")), h("p", {}, T("{0} asks the Vault app on this Mac for each login. Your passwords stay in the app.", BROWSER)),
    h("div", { class: "eyebrow", style: "margin-bottom:8px" }, T("Your code")), h("div", { class: "pair", "aria-label": T("Pairing code {0}", code) }, code),
    btn, note, h("button", { class: "btn", style: "margin-top:8px", onclick: () => qrScreen("link") }, T("Link with iPhone instead")))));
}

function browserName() {
  const brand = navigator.userAgentData?.brands?.find((b) => /Chrome/.test(b.brand))?.brand || BROWSER;
  return T("{0} on this Mac", brand).replace(/[\u0000-\u001f\u007f]/g, "").trim().slice(0, 40);
}

function locked() {
  if (currentMode === "phone") return lockedPhone();
  setState(T("Locked"));
  const btn = h("button", { class: "btn outline", style: "height:52px;justify-content:space-between;padding:0 16px" }, T("Unlock with Touch ID"), h("span", { "aria-hidden": "true" }, "→"));
  const note = h("p", { class: "mid", style: "margin:10px 0 0;font-size:13px" }, T("Vault asks for Touch ID on your Mac."));
  btn.onclick = async () => {
    btn.disabled = true; note.textContent = T("Look for Touch ID on your Mac…");
    const r = await send({ type: "unlock" });
    if (r.ok && r.state === "unlocked") return main();
    btn.disabled = false; note.textContent = T(r.error) || T("Still locked."); note.className = "red";
  };
  app.replaceChildren(h("main", {}, h("div", { class: "hero" }, h("h1", {}, T("Locked.")), h("p", {}, T("Your logins are sealed in Vault on this Mac.")), btn, note)));
}

// Linked to the iPhone: unlock by scanning again, or with the master password.
function lockedPhone(err) {
  setState(T("Locked"));
  const pw = h("input", { class: "field", type: "password", placeholder: T("Master password"), "aria-label": T("Master password"), autocomplete: "current-password" });
  const go = h("button", { class: "btn", style: "margin-top:8px" }, T("Unlock"));
  const note = h("p", { class: err ? "red" : "mid", style: "margin:10px 0 0;font-size:13px" }, T(err) || T("{0} locks after 30 idle minutes, when your Mac locks, and when {1} quits.", BROWSER, BROWSER));
  const submit = async () => {
    if (!pw.value) return;
    go.disabled = true; go.textContent = "Unlocking…";
    const r = await send({ type: "unlock", master: pw.value });
    pw.value = "";
    if (r.ok) return main();
    go.disabled = false; go.textContent = T("Unlock"); note.textContent = T(r.error) || T("Still locked."); note.className = "red";
  };
  go.onclick = submit;
  pw.addEventListener("keydown", (e) => { if (e.key === "Enter") submit(); });
  const unlinkBtn = h("button", { class: "caps plain", onclick: async () => {
    if (unlinkBtn.dataset.sure) { await send({ type: "unlink" }); currentMode = "mac"; return connect(); }
    unlinkBtn.dataset.sure = "1"; unlinkBtn.textContent = T("Tap again to unlink");
  } }, T("Unlink this browser"));
  app.replaceChildren(h("main", {}, h("div", { class: "hero" },
    h("h1", {}, T("Locked.")), h("p", {}, T("Your logins are sealed in {0}.", BROWSER)),
    h("button", { class: "btn primary", style: "height:48px", onclick: () => qrScreen("unlock") }, T("Unlock with iPhone")),
    h("div", { class: "eyebrow", style: "margin:18px 0 8px" }, T("Or use your master password")), pw, go, note,
    h("div", { style: "margin-top:14px" }, unlinkBtn))));
  if (!err) pw.focus();
}

// A login saved for a different site than this one needs the master password (iPhone-linked mode).
function confirmMaster(l, retry) {
  const pw = h("input", { class: "field", type: "password", placeholder: T("Master password"), "aria-label": T("Master password") });
  const note = h("p", { class: "mid", style: "margin:10px 0 0;font-size:13px" }, T("{0} is saved for {1}, not this page. Enter your master password to use it here.", l.title, l.host || "another site"));
  const go = async () => { const m = pw.value; pw.value = ""; if (m) await retry(m); };
  pw.addEventListener("keydown", (e) => { if (e.key === "Enter") go(); });
  clearTimers();
  app.replaceChildren(h("main", {}, h("div", { class: "hero" }, h("h1", {}, T("Different site")), note, h("div", { style: "height:12px" }), pw,
    h("div", { class: "two", style: "margin-top:8px" }, h("button", { class: "btn", onclick: main }, T("Cancel")), h("button", { class: "btn primary", onclick: go }, T("Continue"))))));
  pw.focus();
}

// ---------- unlocked ----------

function main() {
  setState(T("Unlocked"), true);
  const tabs = [["site", T("This site")], ["search", T("Search")], ["gen", T("Generate")]];
  const nav = h("nav", { role: "tablist" }, tabs.map(([k, label]) =>
    h("button", { role: "tab", "aria-selected": String(tab === k), onclick: () => { tab = k; main(); } }, label)));
  const body = h("main", {});
  const footer = h("footer", {}, h("span", { class: "eyebrow" }, currentMode === "phone" ? T("Synced with iPhone") : "⌘⇧L opens Vault"),
    h("button", { class: "caps", onclick: async () => { await send({ type: "lock" }); locked(); } }, T("Lock")));
  app.replaceChildren(nav, body, footer);
  clearTimers();
  if (tab === "site") site(body);
  if (tab === "search") search(body);
  if (tab === "gen") generator(body);
}

async function site(body) {
  const r = await send({ type: "tab-logins" });
  if (!r.ok) return start();
  const head = h("div", { class: "sub eyebrow" }, r.host ? T("Saved for {0}", r.host) : T("Not a website"));
  if (!r.logins.length) {
    body.replaceChildren(head, h("div", { class: "empty" }, r.host ? T("No logins saved for {0} yet. Sign in or sign up and Vault offers to save it.", r.host) : T("Open a website to see its logins.")),
      h("div", { class: "pad two" }, h("button", { class: "btn", onclick: () => { tab = "search"; main(); } }, T("Search all")),
        h("button", { class: "btn", onclick: () => { tab = "gen"; main(); } }, T("New password"))));
    return;
  }
  body.replaceChildren(head, h("div", { class: "list" }, r.logins.map((l) => loginRow(l, true))));
}

const ICONS = {
  user: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.4"><circle cx="8" cy="5.5" r="2.7"/><path d="M2.8 14c.6-2.8 2.7-4.3 5.2-4.3s4.6 1.5 5.2 4.3"/></svg>',
  key: '<svg viewBox="0 0 16 16" width="15" height="15" fill="none" stroke="currentColor" stroke-width="1.4"><circle cx="5" cy="8" r="2.8"/><path d="M7.8 8h6.2M12 8v2.4M14 8v1.6"/></svg>',
};
function iconButton(kind, label, onclick) {
  const b = h("button", { class: "ib", title: label, "aria-label": label, onclick });
  b.innerHTML = ICONS[kind];
  return b;
}

function loginRow(l, sameSite) {
  const who = h("div", { class: "who" }, h("div", { class: "t" }, l.title), h("div", { class: "u" }, l.username || l.host || T("No username")));
  if (l.totp) who.append(otpChip(l));
  const acts = h("div", { class: "acts" },
    iconButton("user", T("Copy username"), (e) => { e.stopPropagation(); copyField(l, "username"); }),
    iconButton("key", sameSite || currentMode === "phone" ? T("Copy password") : T("Copy password (asks for Touch ID)"), (e) => { e.stopPropagation(); copyField(l, "password"); }),
    h("button", { class: "caps outline", onclick: (e) => { e.stopPropagation(); fill(l); } }, T("Fill")));
  return h("div", { class: "row" }, tile(l), who, acts);
}

function otpChip(l) {
  const chip = h("button", { class: "otp", title: T("Copy 2FA code"), "aria-label": T("Copy 2FA code") });
  let code = "", left = 0;
  const draw = () => chip.replaceChildren(ring(left), h("span", { class: "code", style: "font-size:13px" }, prettyCode(code)), h("span", { class: "mono muted", style: "font-size:11px" }, `${left}s`));
  const load = async () => { const c = await send({ type: "code", id: l.id }); if (c.ok) { code = c.code; left = c.seconds; draw(); } };
  chip.onclick = async (e) => { e.stopPropagation(); if (code) await copySecret(code, "2FA code"); };
  load();
  timers.push(setInterval(() => { left -= 1; if (left <= 0) load(); else draw(); }, 1000));
  return chip;
}

async function fill(l, master) {
  const r = await send({ type: "tab-fill", id: l.id, master });
  if (r.ok) return window.close();
  if (r.code === "confirm") return confirmMaster(l, (m) => fill(l, m));
  if (master) main();
  toast(r.error || T("Could not fill"));
}

async function copyField(l, field, master) {
  const r = await send({ type: "copy-secret", id: l.id, field, master });
  if (r.code === "confirm") return confirmMaster(l, (m) => copyField(l, field, m));
  if (master) main();
  if (!r.ok) return toast(r.error || T("Could not copy"));
  await copySecret(r.value || "", field === "username" ? "Username" : "Password");
}

function search(body) {
  const input = h("input", { class: "field", type: "text", placeholder: T("Search names, usernames, sites"), "aria-label": T("Search logins"), autofocus: true, spellcheck: "false" });
  const results = h("div", { class: "list" });
  const note = h("div", { class: "sub eyebrow" }, T("Favorites"));
  let seq = 0;
  const run = async () => {
    const mine = ++seq;
    const r = await send({ type: "search", q: input.value });
    if (mine !== seq) return;
    note.textContent = input.value ? T("{0} found", r.logins?.length || 0) : T("Favorites");
    clearTimers();
    results.replaceChildren(...(r.logins || []).map((l) => loginRow(l, false)));
    if (!r.logins?.length) results.append(h("div", { class: "empty" }, input.value ? T("Nothing matches.") : T("Star logins in Vault to see them here.")));
  };
  input.addEventListener("input", run);
  body.replaceChildren(h("div", { class: "pad" }, input), h("div", { style: "height:8px" }), note, results);
  input.focus();
  run();
}

// ---------- generator ----------

const DEFAULTS = { style: "Characters", length: 20, words: 5, symbols: "1", digits: "1" };

async function generator(body) {
  let o = { ...DEFAULTS, ...((await chrome.storage.local.get("gen")).gen || {}) };
  const out = h("div", { class: "gen", "aria-live": "polite" });
  const bits = h("span", { class: "eyebrow" });
  const strength = h("span", { class: "eyebrow amber" });
  let current = "";

  const make = async () => {
    const r = await send({ type: "generate", options: o, remember: true });
    if (!r.ok) { out.textContent = T(r.error) || T("Could not make a password."); return; }
    current = r.password; out.textContent = current;
    const b = entropy(current, o);
    bits.textContent = `${Math.round(b)} bits`;
    strength.textContent = b >= 100 ? T("Very strong") : b >= 70 ? T("Strong") : b >= 50 ? T("Fair") : T("Weak");
  };

  const seg = h("div", { class: "seg", role: "group", "aria-label": T("Style") }, ["Characters", "Words"].map((s) =>
    h("button", { "aria-pressed": String(o.style === s), onclick: () => { o.style = s; generator(body); } }, T(s))));
  const isWords = o.style === "Words";
  const lenLabel = h("span", { class: "mono" }, isWords ? T("{0} words", o.words) : T("{0} characters", o.length));
  const slider = h("input", { type: "range", min: isWords ? 3 : 8, max: isWords ? 10 : 64, value: isWords ? o.words : o.length, "aria-label": T("Length") });
  slider.oninput = () => { if (isWords) o.words = +slider.value; else o.length = +slider.value; lenLabel.textContent = isWords ? T("{0} words", o.words) : T("{0} characters", o.length); make(); };
  const toggle = (key, label) => {
    const box = h("input", { type: "checkbox", class: "switch", "aria-label": label });
    box.checked = o[key] === "1";
    box.onchange = () => { o[key] = box.checked ? "1" : "0"; make(); };
    return h("label", { class: "opt" }, h("span", {}, label), box);
  };

  body.replaceChildren(h("div", { class: "pad" },
    out, h("div", { class: "strength" }, strength, bits),
    h("div", { class: "opts" },
      h("div", { class: "opt" }, h("span", {}, T("Style")), seg),
      h("div", { class: "opt" }, lenLabel, slider),
      toggle("symbols", T("Special characters")),
      toggle("digits", T("Numbers"))),
    h("div", { class: "two" },
      h("button", { class: "btn", onclick: make }, T("New one")),
      h("button", { class: "btn", onclick: () => current && copySecret(current, "Password") }, T("Copy"))),
    h("button", { class: "btn primary", style: "margin-top:8px", onclick: async () => { if (!current) return; await send({ type: "tab-generated", password: current }); window.close(); } }, T("Fill on this page"))));
  make();
}

function entropy(p, o) {
  if (o.style === "Words") return o.words * Math.log2(6216) + (o.digits === "1" ? Math.log2(10) : 0) + (o.symbols === "1" ? Math.log2(30) : 0);
  let pool = 0;
  if (/[a-z]/.test(p)) pool += 26; if (/[A-Z]/.test(p)) pool += 26; if (/[0-9]/.test(p)) pool += 10; if (/[^a-zA-Z0-9]/.test(p)) pool += 30;
  return p.length * Math.log2(pool || 1);
}

start();
