// Vault for Chrome, iPhone-linked mode: the extension keeps its own end-to-end encrypted copy of
// the vault, synced through the same Cloudflare server the iPhone and Mac use.
//
// What is stored where:
// - chrome.storage.local (on disk): the vault ID, the SEALED vault exactly as the server has it,
//   and the locked key envelope. Nothing readable without the vault key.
// - chrome.storage.session (memory only, gone when Chrome quits): the vault key while unlocked.
// The key arrives sealed from your iPhone (scan + Face ID) or is unwrapped from your master
// password. It is never written to disk and is dropped after 30 idle minutes or when the Mac locks.
// The browser this copy runs in, for messages and the synced device list.
// globalThis, not self: the tests load this file in Node, which has no page location.
const PROTO = globalThis.location?.protocol;
export const BROWSER = PROTO === "moz-extension:" ? "Firefox" : PROTO === "safari-web-extension:" ? "Safari" : "Chrome";

const SYNC = "https://YOUR-SYNC-HOST/vault-sync/";
const IDLE_MS = 30 * 60 * 1000;
const enc = new TextEncoder(), dec = new TextDecoder();

// ---------- bytes ----------
const b64 = (u8) => { let s = ""; for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode(...u8.subarray(i, i + 0x8000)); return btoa(s); };
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const b64url = (u8) => b64(u8).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const hex = (u8) => [...u8].map((b) => b.toString(16).padStart(2, "0")).join("");
const rand = (n) => crypto.getRandomValues(new Uint8Array(n));

// ---------- crypto, matching the iPhone and Mac apps ----------
async function hkdf(ikm, info, len, salt = new Uint8Array(0)) {
  const k = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(info) }, k, len * 8));
}
const aesKey = (raw) => crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
async function open(combined, key, aad) {   // CryptoKit "combined": 12-byte nonce, ciphertext, 16-byte tag
  return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: combined.subarray(0, 12), additionalData: enc.encode(aad) }, key, combined.subarray(12)));
}
async function seal(plain, key, aad) {
  const iv = rand(12);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: enc.encode(aad) }, key, plain));
  const out = new Uint8Array(12 + ct.length); out.set(iv); out.set(ct, 12); return out;
}
const vaultID = async (raw) => hex(await hkdf(raw, "vault-sync-id-v1", 16));
const authToken = async (raw) => hex(await hkdf(raw, "vault-sync-auth-v1", 32));
export async function linkConfirmationCode(channel, browserPub, senderPub) {
  const transcript = new Uint8Array([...enc.encode("vault-link-confirm-v1"), ...enc.encode(channel), ...browserPub, ...senderPub]);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", transcript));
  return String(new DataView(digest.buffer).getUint32(0) % 100_000_000).padStart(8, "0");
}
export async function browserCheckCode(channel, browserPub) {
  const transcript = new Uint8Array([...enc.encode("vault-link-browser-check-v1"), ...enc.encode(channel), ...browserPub]);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", transcript));
  return hex(digest.subarray(0, 8)).toUpperCase().match(/.{4}/g).join("-");
}

async function unwrapWithMaster(envelopeB64, master) {
  const env = JSON.parse(dec.decode(unb64(envelopeB64)));
  if (!env.passwordWrap || !env.salt || !env.iterations) throw new Error(`Link ${BROWSER} again to restore master-password unlock.`);
  const pw = await crypto.subtle.importKey("raw", enc.encode(master.normalize("NFC")), "PBKDF2", false, ["deriveBits"]);
  const bits = new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt: unb64(env.salt), iterations: env.iterations }, pw, 256));
  try { return await open(unb64(env.passwordWrap), await aesKey(bits), "pw"); } finally { bits.fill(0); }
}

// Removes the master-password wrap, keeping the recovery wrap that sync uploads. After this only a
// new QR link (which brings the current wrap) turns master-password unlock back on.
function withoutPasswordWrap(envelopeB64) {
  const env = JSON.parse(dec.decode(unb64(envelopeB64)));
  delete env.passwordWrap; delete env.iterations;
  return b64(enc.encode(JSON.stringify(env)));
}
async function dropPasswordUnlock(why) {
  const ph = await linked();
  if (ph?.envelope) await setLinked({ ...ph, envelope: withoutPasswordWrap(ph.envelope), passwordOff: why });
}

// ---------- wrong master password tries ----------
// Kept on disk so closing Chrome does not reset it. Five free tries, then a wait that grows
// (30 s, 1 min, 5 min, then 15 min). After 10 wrong tries in a row the master-password wrap is
// removed and only a QR unlock from the iPhone works. Counted BEFORE the slow password check.
const FREE_TRIES = 5, DROP_AFTER = 10, WAITS = [30, 60, 300, 900];
export const waitAfter = (n) => (n < FREE_TRIES ? 0 : WAITS[Math.min(n - FREE_TRIES, WAITS.length - 1)] * 1000);
const pretty = (ms) => { const s = Math.ceil(ms / 1000); return s < 60 ? `${s} seconds` : `${Math.ceil(s / 60)} minute${s > 60 ? "s" : ""}`; };
const failure = (code, error) => Object.assign(new Error(error), { code });
let masterQueue = Promise.resolve();

function tryMaster(master) {
  const run = masterQueue.then(async () => {
    const ph = await linked();
    const f = (await chrome.storage.local.get("pwFails")).pwFails || { n: 0, at: 0 };
    const left = f.at + waitAfter(f.n) - Date.now();
    if (left > 0) throw failure("wait", `Too many wrong tries. Try again in ${pretty(left)}, or unlock with your iPhone's QR code.`);
    await chrome.storage.local.set({ pwFails: { n: f.n + 1, at: Date.now() } });
    let raw;
    try { raw = await unwrapWithMaster(ph.envelope, master); }
    catch (e) {
      if (/Link (Chrome|Firefox|Safari) again/.test(e.message)) {
        await chrome.storage.local.set({ pwFails: f });   // not a guess: there was nothing to check
        throw failure("relink", ph.passwordOff === "changed"
          ? `Your master password was changed. Scan the QR code with your iPhone to unlock ${BROWSER}.`
          : ph.passwordOff === "tries" ? `Too many wrong tries. Scan the QR code with your iPhone to unlock ${BROWSER}.` : e.message);
      }
      if (f.n + 1 >= DROP_AFTER) {
        await dropPasswordUnlock("tries");
        throw failure("relink", `Too many wrong tries. Master-password unlock is off in ${BROWSER} until you scan the QR code with your iPhone.`);
      }
      throw failure("wrong", "Wrong master password.");
    }
    await chrome.storage.local.set({ pwFails: { n: 0, at: 0 } });
    return raw;
  });
  masterQueue = run.catch(() => {});
  return run;
}

function recoveryEnvelope(envelopeB64) {
  const { version, salt, recoveryWrap } = JSON.parse(dec.decode(unb64(envelopeB64)));
  if (version !== 1 || !salt || !recoveryWrap) throw new Error("The local key envelope is missing.");
  return b64(enc.encode(JSON.stringify({ version, salt, recoveryWrap })));
}

// ---------- state ----------
let payload = null;      // decrypted vault, kept only in this worker's memory while unlocked
let keyRaw = null;
let link = null;         // { channel, priv, pubB64, at } while a QR code is showing

async function linked() { return (await chrome.storage.local.get("phone")).phone || null; }
async function setLinked(p) { await chrome.storage.local.set({ phone: p }); }

async function sessionKey(refresh = false) {
  const s = await chrome.storage.session.get(["lkey", "lastUse"]);
  if (!s.lkey) return null;
  if (Date.now() - (s.lastUse || 0) > IDLE_MS) { await lock(); return null; }
  if (refresh) await chrome.storage.session.set({ lastUse: Date.now() });
  return unb64(s.lkey);
}

export async function lock() {
  await chrome.storage.session.remove(["lkey", "lastUse"]);
  payload = null; keyRaw?.fill(0); keyRaw = null;
}

async function unlockWith(raw) {
  const ph = await linked();
  if (!ph || (await vaultID(raw)) !== ph.id) throw new Error("That is a different vault.");
  await chrome.storage.session.setAccessLevel?.({ accessLevel: "TRUSTED_CONTEXTS" });
  await chrome.storage.session.set({ lkey: b64(raw), lastUse: Date.now() });
  keyRaw = raw; payload = null;
  await pull(true);
}

async function ready(refresh = false) {
  const raw = await sessionKey(refresh);
  if (!raw) return null;
  if (!keyRaw || b64(keyRaw) !== b64(raw)) { keyRaw = raw; payload = null; }
  if (!payload) {
    const ph = await linked();
    payload = JSON.parse(dec.decode(await open(unb64(ph.sealed), await aesKey(keyRaw), "vault-v1")));
    if (ph.syncPinned && payload.syncRevision !== ph.version) throw new Error("Sync rollback detected. Your local vault was not changed.");
  }
  pull(false).catch(() => {});   // refresh in the background, at most every 30 seconds
  return payload;
}

// ---------- sync ----------
let lastPull = 0, pulling = null;
async function pull(force) {
  if (!force && Date.now() - lastPull < 30000) return;
  if (pulling) return pulling;
  pulling = (async () => {
    const ph = await linked();
    const r = await fetch(`${SYNC}v/${ph.id}`, { headers: { authorization: `Bearer ${await authToken(keyRaw)}` }, cache: "no-store" });
    if (r.status === 404) throw new Error("Your iPhone has not synced this vault yet. Turn on Sync in Vault on your iPhone.");
    if (r.status === 410) { await lock(); throw new Error(`Link ${BROWSER} again. This vault key was rotated.`); }
    if (!r.ok) throw new Error("Could not reach the sync server.");
    const { version, payload: sealedB64 } = await r.json();
    const remote = await checkedRemote(ph, version, sealedB64);
    payload = payload ? merge(payload, remote) : remote;
    await setLinked({ ...ph, ...masterStamp(ph, remote), version, sealed: sealedB64, syncPinned: remote.syncRevision === version, syncedAt: Date.now() });
    lastPull = Date.now();
    if (!ph.seenAt || Date.now() - ph.seenAt > 6 * 3600 * 1000) await touchDevice();
  })().finally(() => { pulling = null; });
  return pulling;
}

// The apps stamp the vault when the master password is changed or reset. A newer stamp than the one
// seen when Chrome was linked means the master-password wrap Chrome holds is the OLD password: drop it.
function masterStamp(ph, remote) {
  const stamp = remote.masterChanged ?? null;
  if (ph.adoptStamp || !("masterStamp" in ph)) return { masterStamp: stamp, adoptStamp: false };
  if (stamp !== null && (ph.masterStamp === null || stamp > ph.masterStamp)) {
    return { masterStamp: stamp, envelope: withoutPasswordWrap(ph.envelope), passwordOff: "changed" };
  }
  return {};
}

async function checkedRemote(ph, version, sealedB64) {
  if (ph.version && (version < ph.version ||
      (version === ph.version && ph.sealed && ph.sealed !== sealedB64))) {
    throw new Error("Sync rollback detected. Your local vault was not changed.");
  }
  const remote = JSON.parse(dec.decode(await open(unb64(sealedB64), await aesKey(keyRaw), "vault-v1")));
  if (remote.syncRevision !== version && (remote.syncRevision !== undefined || ph.syncPinned ||
      (ph.version && version !== ph.version))) {
    throw new Error("Sync rollback detected. Your local vault was not changed.");
  }
  return remote;
}

async function push() {
  for (let i = 0; i < 3; i++) {
    const ph = await linked();
    const outgoing = { ...payload, syncRevision: ph.version + 1 };
    const sealed = b64(await seal(enc.encode(JSON.stringify(outgoing)), await aesKey(keyRaw), "vault-v1"));
    const r = await fetch(`${SYNC}v/${ph.id}`, {
      method: "PUT", cache: "no-store",
      headers: { authorization: `Bearer ${await authToken(keyRaw)}`, "content-type": "application/json" },
      body: JSON.stringify({ version: ph.version, payload: sealed, envelope: recoveryEnvelope(ph.envelope) }),
    });
    if (r.ok) {
      const { version } = await r.json();
      if (version !== ph.version + 1) throw new Error("Sync rollback detected. Your local vault was not changed.");
      payload = outgoing;
      await setLinked({ ...ph, version, sealed, syncPinned: true, syncedAt: Date.now() }); return;
    }
    if (r.status === 409) {
      const c = await r.json();
      const remote = await checkedRemote(ph, c.version, c.payload);
      payload = merge(payload, remote);
      await setLinked({ ...ph, version: c.version, sealed: c.payload, syncPinned: remote.syncRevision === c.version });
      continue;
    }
    if (r.status === 413) throw new Error("Your vault is too large to sync. Remove large notes, then try again.");
    throw new Error("Could not save to the sync server.");
  }
  throw new Error("Could not save, try again.");
}

// Same rules as the apps: newest change wins per item, deletions are remembered.
export function merge(a, b) {
  const out = { ...a };
  const tomb = { ...(a.deleted || {}) };
  for (const [k, v] of Object.entries(b.deleted || {})) tomb[k] = Math.max(tomb[k] ?? -Infinity, v);
  const oldest = Date.now() / 1000 - 180 * 86400;   // deletion markers are kept 180 days, as in the apps
  for (const k of Object.keys(tomb)) if (tomb[k] <= oldest) delete tomb[k];
  const byId = new Map();
  for (const it of [...a.items, ...b.items]) { const cur = byId.get(it.id); if (!cur || it.modified > cur.modified) byId.set(it.id, it); }
  // "Last used" is not an edit: keep the latest from either side. Old passwords: at most 20 per item.
  for (const it of [...a.items, ...b.items]) {
    const cur = byId.get(it.id);
    if (it.lastUsed != null && (cur.lastUsed == null || it.lastUsed > cur.lastUsed)) byId.set(it.id, { ...cur, lastUsed: it.lastUsed });
  }
  for (const [id, it] of byId) if ((it.history || []).length > 20) byId.set(id, { ...it, history: it.history.slice(0, 20) });
  out.items = [...byId.values()].filter((it) => !(it.id in tomb) || tomb[it.id] < it.modified).sort((x, y) => x.created - y.created);
  // Items in the Trash for more than 30 days are deleted for good, as in the apps.
  const trashLimit = Date.now() / 1000 - 30 * 86400;
  for (const it of out.items.filter((i) => i.trashed != null && i.trashed < trashLimit)) tomb[it.id] = Math.max(Date.now() / 1000, it.modified);
  out.items = out.items.filter((i) => !(i.trashed != null && i.trashed < trashLimit));
  out.deleted = Object.keys(tomb).length ? tomb : undefined;
  if ((b.masterChanged ?? -Infinity) > (a.masterChanged ?? -Infinity)) out.masterChanged = b.masterChanged;
  if ((b.aiEnabledChanged ?? -Infinity) > (a.aiEnabledChanged ?? -Infinity)) { out.aiEnabled = b.aiEnabled; out.aiEnabledChanged = b.aiEnabledChanged; }
  if ((b.quickUsernamesChanged ?? -Infinity) > (a.quickUsernamesChanged ?? -Infinity)) { out.quickUsernames = b.quickUsernames; out.quickUsernamesChanged = b.quickUsernamesChanged; }
  const devs = new Map();
  for (const d of [...(a.devices || []), ...(b.devices || [])]) { const c = devs.get(d.id); if (!c || d.lastSeen > c.lastSeen) devs.set(d.id, d); }
  out.devices = devs.size ? [...devs.values()] : undefined;
  const logs = new Map(); for (const e of [...(a.aiLog || []), ...(b.aiLog || [])]) logs.set(e.id, e);
  out.aiLog = [...logs.values()].sort((x, y) => y.date - x.date).slice(0, 500);
  for (const k of Object.keys(out)) if (out[k] === undefined) delete out[k];
  return out;
}

async function touchDevice() {
  const ph = await linked();
  const me = { id: ph.deviceId, name: BROWSER, platform: BROWSER, lastSeen: Date.now() / 1000 };
  payload.devices = [...(payload.devices || []).filter((d) => d.id !== me.id), me];
  await push();
  await setLinked({ ...(await linked()), seenAt: Date.now() });
}

// ---------- link by QR ----------

export async function linkStart() {
  await chrome.storage.session.remove("pendingLink");
  const pair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  link = { channel: hex(rand(16)), priv: pair.privateKey, pub, at: Date.now() };
  return { ok: true, text: `vault-link:${link.channel}.${b64url(pub)}`,
    browserCode: await browserCheckCode(link.channel, pub) };
}

export async function linkPoll() {
  if ((await chrome.storage.session.get("pendingLink")).pendingLink) return { ok: false, code: "confirm" };
  if (!link || Date.now() - link.at > 9 * 60 * 1000) return { ok: false, code: "expired" };
  const r = await fetch(`${SYNC}link/${link.channel}`, { cache: "no-store" }).catch(() => null);
  if (!r || r.status === 404) return { ok: false, code: "waiting" };
  if (!r.ok) return { ok: false, code: "error", error: "Could not reach the sync server." };
  const { pub, box } = await r.json();
  try {
    const phonePub = await crypto.subtle.importKey("raw", unb64(pub), { name: "ECDH", namedCurve: "P-256" }, false, []);
    const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: phonePub }, link.priv, 256));
    const sym = await aesKey(await hkdf(shared, link.channel, 32, enc.encode("vault-link-v1")));
    shared.fill(0);
    const msg = JSON.parse(dec.decode(await open(unb64(box), sym, "link")));
    const raw = unb64(msg.key);
    if ((await vaultID(raw)) !== msg.id || typeof msg.envelope !== "string" || !msg.envelope) throw new Error("bad");
    const code = await linkConfirmationCode(link.channel, link.pub, unb64(pub));
    link = null;
    await chrome.storage.session.setAccessLevel?.({ accessLevel: "TRUSTED_CONTEXTS" });
    await chrome.storage.session.set({ pendingLink: { id: msg.id, key: msg.key, envelope: msg.envelope, from: msg.from || "iPhone",
      code, at: Date.now() } });
    raw.fill(0);
    return { ok: false, code: "confirm" };
  } catch (e) {
    link = null;
    return { ok: false, code: "error", error: e.message === "bad" ? "That code did not check out. Try again." : e.message || "Linking failed." };
  }
}

// ---------- link by scanning only (no typed codes) ----------
// The same handshake the iPhone uses to link a Mac (Shared/DeviceLink.swift). Chrome shows
// vault-chrome2:<channel>.<compressed public key>.<name>. The iPhone says hello sealed to that key,
// with a commitment to its nonce; Chrome answers with its own nonce; the iPhone reveals its nonce.
// Both show the same 6-digit number. Chrome fetches the vault only after They Match is clicked here,
// and only from the iPhone key it showed the number for.

let link2 = null;
const sha = async (u8) => new Uint8Array(await crypto.subtle.digest("SHA-256", u8));
const cat = (...parts) => { const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0)); let i = 0; for (const p of parts) { out.set(p, i); i += p.length; } return out; };
const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);
export async function link2Sub(tag, channel) { return hex((await sha(enc.encode(`vault-link-mac-v2/${tag}/${channel}`))).subarray(0, 16)); }
export async function link2Commit(nonce) { return sha(cat(enc.encode("vault-link-mac-v2-commit"), nonce)); }
export async function link2Number(channel, macKey, phoneKey, macNonce, phoneNonce) {
  const d = await sha(cat(enc.encode("vault-link-mac-v2-match"), enc.encode(channel), macKey, phoneKey, macNonce, phoneNonce));
  const n = String(new DataView(d.buffer).getBigUint64(0) % 1000000n).padStart(6, "0");
  return `${n.slice(0, 3)} ${n.slice(3)}`;
}
const compressed = (pub) => cat(new Uint8Array([2 | (pub[64] & 1)]), pub.subarray(1, 33));
async function link2Key(priv, otherPub, channel) {
  const other = await crypto.subtle.importKey("raw", otherPub, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: other }, priv, 256));
  try { return await aesKey(await hkdf(shared, channel, 32, enc.encode("vault-link-mac-v2"))); } finally { shared.fill(0); }
}
const getBox = async (channel) => {
  const r = await fetch(`${SYNC}link/${channel}`, { cache: "no-store" }).catch(() => null);
  if (!r) return { busy: true };
  if (r.status === 404) return null;
  if (!r.ok) return { busy: true };
  const { pub, box } = await r.json();
  return { pub: unb64(pub), box: unb64(box) };
};
const json = (u8) => JSON.parse(dec.decode(u8));

export async function link2Start(name = BROWSER) {
  name = String(name).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g, "").trim().slice(0, 40).trim() || BROWSER;
  const pair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  link2 = { channel: hex(rand(16)), priv: pair.privateKey, pub, nonce: rand(32), at: Date.now(), name };
  return { ok: true, text: `vault-chrome2:${link2.channel}.${b64url(compressed(pub))}.${b64url(enc.encode(name))}` };
}

export function link2Cancel() { if (link2) link2.nonce.fill(0); link2 = null; return { ok: true }; }
export function link2Match() { if (link2?.number) link2.matched = true; return { ok: !!link2?.matched }; }

// One step per call. Returns waiting, connected (the iPhone said hello), compare (with the number),
// waitingForPhone, done, or an error that ends the attempt.
export async function link2Poll() {
  const L = link2;
  if (!L || Date.now() - L.at > 9 * 60 * 1000) { link2Cancel(); return { ok: false, code: "expired", error: "The link expired. Scan a new QR code." }; }
  const fail = (error = "That link did not check out. Scan a new QR code.") => { link2Cancel(); return { ok: false, code: "error", error }; };
  try {
    if (!L.key) {
      const m = await getBox(L.channel);
      if (!m || m.busy) return { ok: false, code: "waiting" };
      const key = await link2Key(L.priv, m.pub, L.channel);
      const hello = json(await open(m.box, key, "lm2-hello"));
      if (hello.v !== 2 || typeof hello.commit !== "string" || unb64(hello.commit).length !== 32) return fail();
      const reply = await seal(enc.encode(JSON.stringify({ v: 2, nonce: b64(L.nonce) })), key, "lm2-reply");
      const put = await fetch(`${SYNC}link/${await link2Sub("reply", L.channel)}`, { method: "PUT",
        headers: { "content-type": "application/json" }, body: JSON.stringify({ pub: b64(L.pub), box: b64(reply) }) }).catch(() => null);
      if (!put?.ok) return fail("Could not reach the sync server. Scan a new QR code.");
      Object.assign(L, { key, phoneKey: m.pub, commit: unb64(hello.commit), from: String(hello.from || "iPhone").slice(0, 40) });
      return { ok: false, code: "connected", from: L.from };
    }
    if (!L.number) {
      const m = await getBox(await link2Sub("reveal", L.channel));
      if (!m || m.busy) return { ok: false, code: "connected", from: L.from };
      if (!same(m.pub, L.phoneKey)) return fail();
      const reveal = json(await open(m.box, L.key, "lm2-reveal"));
      const nonce = unb64(reveal.nonce || "");
      if (reveal.v !== 2 || nonce.length !== 32 || !same(await link2Commit(nonce), L.commit)) return fail();
      L.number = await link2Number(L.channel, L.pub, L.phoneKey, L.nonce, nonce);
    }
    if (!L.matched) return { ok: false, code: "compare", number: L.number, from: L.from };
    const m = await getBox(await link2Sub("vault", L.channel));
    if (!m || m.busy) return { ok: false, code: "waitingForPhone", number: L.number, from: L.from };
    if (!same(m.pub, L.phoneKey)) return fail();
    const pkg = json(await open(m.box, L.key, "lm2-vault"));
    const e = pkg.envelope || {};
    const raw = unb64(pkg.key || "");
    try {
      if (pkg.v !== 2 || raw.length !== 32 || (await vaultID(raw)) !== pkg.id || e.version !== 1 || !e.salt || !e.passwordWrap ||
          !e.recoveryWrap || !Number.isInteger(e.iterations) || e.bioWrap || e.bioKey) return fail();
      link2Cancel();
      const envelope = b64(enc.encode(JSON.stringify({ version: e.version, salt: e.salt, iterations: e.iterations,
        passwordWrap: e.passwordWrap, recoveryWrap: e.recoveryWrap })));
      // The iPhone's marker of the newest vault it has seen: the first pull may not go back past it.
      const cp = pkg.checkpoint;
      const minVersion = cp && cp.id === pkg.id && Number.isInteger(cp.version) && cp.version > 0 ? cp.version : 0;
      const done = await adoptLink({ id: pkg.id, key: pkg.key, envelope, from: String(pkg.from || L.from).slice(0, 40), minVersion });
      return done.ok ? { ok: true, code: "done" } : done;
    } finally { raw.fill(0); }
  } catch {
    return fail();
  }
}

export async function linkConfirm(code) {
  const pending = (await chrome.storage.session.get("pendingLink")).pendingLink;
  if (!pending || Date.now() - pending.at > 9 * 60 * 1000) {
    await chrome.storage.session.remove("pendingLink");
    return { ok: false, code: "expired", error: "The link expired. Scan a new QR code." };
  }
  if (String(code).replace(/\s/g, "") !== pending.code) {
    await chrome.storage.session.remove("pendingLink");
    return { ok: false, code: "denied", error: "That code did not match. Scan a new QR code." };
  }
  const result = await adoptLink(pending);
  if (result.ok) await chrome.storage.session.remove("pendingLink");
  return result;
}

// Saves a link the user confirmed and unlocks with the key it brought.
async function adoptLink(pending) {
  const old = await chrome.storage.local.get(["phone", "mode"]);
  const ph = old.phone;
  const raw = unb64(pending.key);
  try {
    // A new link brings the current master-password wrap: adopt the vault's stamp on the first pull.
    if (!ph || ph.id !== pending.id) await setLinked({ id: pending.id, deviceId: crypto.randomUUID().toUpperCase(),
      version: pending.minVersion || 0, sealed: "", envelope: pending.envelope, from: pending.from, adoptStamp: true });
    else await setLinked({ ...ph, envelope: pending.envelope, adoptStamp: true, passwordOff: undefined });
    await unlockWith(raw);
    await chrome.storage.local.set({ mode: "phone" });
    return { ok: true };
  } catch (e) {
    await lock();
    if (ph) await setLinked(ph); else await chrome.storage.local.remove("phone");
    if (old.mode) await chrome.storage.local.set({ mode: old.mode }); else await chrome.storage.local.remove("mode");
    return { ok: false, code: "error", error: e.message || "Linking failed." };
  } finally { raw.fill(0); }
}

export async function unlink() {
  await lock();
  await chrome.storage.local.remove(["phone", "mode"]);
  return { ok: true };
}

// ---------- the same requests the Mac app answers ----------

function host(raw) {
  let t = String(raw || "").trim().toLowerCase();
  if (!t) return null;
  if (!t.includes("://")) t = "https://" + t;
  let h; try { h = new URL(t).hostname; } catch { return null; }
  if (!h.includes(".")) return null;
  return h.startsWith("www.") ? h.slice(4) : h;
}
function base(h) {
  const p = h.split(".");
  if (p.length <= 2) return h;
  const two = ["co.uk", "com.au", "co.jp", "com.br", "co.nz", "org.uk", "gov.uk", "com.mx", "co.in"];
  return two.includes(p.slice(-2).join(".")) ? p.slice(-3).join(".") : p.slice(-2).join(".");
}
export function matches(saved, requested) {
  if (String(requested).includes("://") && !String(requested).toLowerCase().startsWith("https://")) return false;
  const s = host(saved), r = host(requested);
  return !!s && !!r && (r === s || r.endsWith("." + s));
}
function displayName(it) {
  const t = (it.title || "").trim();
  const looksLikeHost = t && !t.includes(" ") && t.includes(".");
  if (t && !looksLikeHost) return t;
  const h = host(t) || it.urls.map(host).find(Boolean);
  if (!h) return t || it.username || "Untitled";
  if (/^[\d.]+$/.test(h)) return h;
  const first = base(h).split(".")[0];
  return first.charAt(0).toUpperCase() + first.slice(1);
}
const siteName = (h) => { const f = base(h).split(".")[0]; return f.charAt(0).toUpperCase() + f.slice(1); };
// Items in the Trash (moved there in the apps) are never offered, filled or updated.
const live = (p) => p.items.filter((i) => !i.trashed);
const logins = () => live(payload).filter((i) => i.kind === "login");
const loginsFor = (u) => logins().filter((i) => i.urls.some((s) => matches(s, u)));
const order = (a, b) => (a.favorite !== b.favorite ? (a.favorite ? -1 : 1) : (b.lastUsed || 0) - (a.lastUsed || 0));
const summary = (it) => ({ id: it.id, title: displayName(it), username: it.username, host: it.urls.map(host).find(Boolean) || "", totp: !!parseOTP(it.otp), favorite: !!it.favorite });

function usernameSuggestions(limit = 8) {
  const out = (payload.quickUsernames || []).filter(Boolean);
  const count = new Map();
  for (const it of logins()) if (it.username) count.set(it.username, (count.get(it.username) || 0) + 1);
  for (const [u] of [...count].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))) if (!out.includes(u)) out.push(u);
  return out.slice(0, limit);
}

export async function command(cmd, req) {
  const ph = await linked();
  if (!ph) return { ok: false, code: "unpaired", error: `Link ${BROWSER} to your vault first.` };
  if (cmd === "lock") { await lock(); return { ok: true, state: "locked" }; }
  if (cmd === "generate") return { ok: true, password: await generate(req) };
  if (cmd === "unlock") {
    if (!req.master) return { ok: false, code: "locked" };
    if (!ph.envelope) return { ok: false, code: "relink", error: `Link ${BROWSER} again to enable master-password unlock.` };
    let raw;
    try { raw = await tryMaster(req.master); }
    catch (e) { return { ok: false, code: e.code || "wrong", error: e.message }; }
    try {
      await unlockWith(raw);
      // The first sync after unlocking may show the master password was changed elsewhere.
      if ((await linked()).passwordOff === "changed") {
        await lock();
        return { ok: false, code: "relink", error: `Your master password was changed. Scan the QR code with your iPhone to unlock ${BROWSER}.` };
      }
      return { ok: true, state: "unlocked" };
    } catch (e) {
      if (/Link (Chrome|Firefox|Safari) again/.test(e.message)) return { ok: false, code: "relink", error: e.message };
      return { ok: false, code: "error", error: e.message };
    }
  }
  let p;
  // Page-controlled focus, form capture, and menu display are passive. Only a
  // deliberate extension action extends the unlock window.
  const refresh = ["fill", "save", "search"].includes(cmd) || (cmd === "code" && req.active === true);
  try { p = await ready(refresh); } catch (e) { return { ok: false, code: "error", error: e.message }; }
  if (cmd === "status") return { ok: true, state: p ? "unlocked" : "locked", mode: "phone", from: ph.from || "iPhone", syncedAt: ph.syncedAt || 0 };
  if (!p) return { ok: false, code: "locked", error: `Vault is locked in ${BROWSER}.` };
  const url = req.url || "";

  switch (cmd) {
    case "logins": {
      const h = host(url);
      if (!h) return { ok: true, host: "", logins: [], usernames: usernameSuggestions() };
      return { ok: true, host: h, logins: loginsFor(h).sort(order).map(summary), usernames: usernameSuggestions() };
    }
    case "search": {
      const q = String(req.q || "").toLowerCase().trim();
      const hits = q ? logins().filter((i) => [displayName(i), i.title, i.username, ...i.urls].some((s) => String(s).toLowerCase().includes(q))) : logins().filter((i) => i.favorite);
      return { ok: true, logins: hits.sort(order).slice(0, 40).map(summary) };
    }
    case "fill": {
      const secure = String(url).toLowerCase().startsWith("https://");
      // Never fill into a page that is not https. Copying from the popup is not filling.
      if (!secure && req.purpose !== "copy") return { ok: false, error: "Vault fills saved logins only on secure websites." };
      const it = live(p).find((i) => i.id === req.id);
      if (!it) return { ok: false, error: "That login is gone." };
      if (!secure || !it.urls.some((s) => matches(s, url))) {
        // A login saved for a different site, or a page that is not https (a new tab included):
        // ask for the master password first (phishing guard).
        if (!req.master) return { ok: false, code: "confirm", error: "Enter your master password to use this login here." };
        try { const raw = await tryMaster(req.master); if (b64(raw) !== b64(keyRaw)) throw failure("denied", "Wrong master password."); }
        catch (e) { return { ok: false, code: e.code === "wrong" ? "denied" : e.code || "denied", error: e.message }; }
      }
      const out = { ok: true, username: it.username, password: it.password };
      const t = parseOTP(it.otp); if (t) Object.assign(out, await totp(t));
      return out;
    }
    case "code": {
      const it = live(p).find((i) => i.id === req.id), t = it && parseOTP(it.otp);
      if (!t) return { ok: false, error: "No 2FA code saved for this login." };
      // Only for the page's own site, or when you picked it yourself in the Vault popup.
      if (req.active !== true && !it.urls.some((s) => matches(s, url))) return { ok: false, code: "denied", error: "That 2FA code belongs to another site." };
      return { ok: true, ...(await totp(t)) };
    }
    case "check": {
      const h = host(url), user = req.username || "", pw = req.password || "";
      if (!h || !pw) return { ok: true, status: "skip" };
      const same = loginsFor(h).filter((i) => i.username.toLowerCase() === user.toLowerCase());
      if (same.some((i) => i.password === pw)) return { ok: true, status: "same" };
      if (same[0]) return { ok: true, status: "update", id: same[0].id, title: displayName(same[0]) };
      return { ok: true, status: "new", title: siteName(h) };
    }
    case "save": {
      const h = host(url), now = Date.now() / 1000, pw = req.password || "";
      if (!h || !pw) return { ok: false, error: "Nothing to save." };
      let it = req.id && live(p).find((i) => i.id === req.id);
      if (it) {
        if (!it.urls.some((s) => matches(s, h))) return { ok: false, error: "That login belongs to another site." };
        if (it.password !== pw) { it.history = [{ password: it.password, changed: it.passwordChanged }, ...(it.history || [])].slice(0, 20); it.password = pw; it.passwordChanged = now; }
        it.modified = now;
      } else {
        it = { id: crypto.randomUUID().toUpperCase(), kind: "login", title: String(req.title || siteName(h)).trim().slice(0, 80) || siteName(h),
          username: String(req.username || "").slice(0, 200), password: pw.slice(0, 500), urls: [`https://${h}`], otp: "", notes: "", fields: [],
          collection: "", favorite: false, aiAllowed: true, created: now, modified: now, passwordChanged: now, lastUsed: now, history: [] };
        p.items.push(it);
      }
      try { await push(); } catch (e) { return { ok: false, error: e.message }; }
      return { ok: true, id: it.id };
    }
  }
  return { ok: false, error: "Unknown request." };
}

// ---------- 2FA codes ----------
function base32(s) {
  const A = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"; let bits = 0, n = 0; const out = [];
  for (const c of s.toUpperCase()) { if ("= -".includes(c)) continue; const v = A.indexOf(c); if (v < 0) return null; bits = (bits << 5) | v; n += 5; if (n >= 8) { out.push((bits >>> (n - 8)) & 255); n -= 8; } }
  return new Uint8Array(out);
}
function parseOTP(raw) {
  const s = String(raw || "").trim(); if (!s) return null;
  let secret, digits = 6, period = 30, alg = "SHA-1";
  if (s.toLowerCase().startsWith("otpauth://")) {
    let u; try { u = new URL(s); } catch { return null; }
    const q = Object.fromEntries([...u.searchParams].map(([k, v]) => [k.toLowerCase(), v]));
    secret = q.secret && base32(q.secret);
    const d = parseInt(q.digits); if (d >= 6 && d <= 8) digits = d;
    const p = parseInt(q.period); if (p > 0) period = p;
    alg = { SHA1: "SHA-1", SHA256: "SHA-256", SHA512: "SHA-512" }[(q.algorithm || "SHA1").toUpperCase()] || "SHA-1";
  } else secret = base32(s);
  return secret && secret.length ? { secret, digits, period, alg } : null;
}
async function totp(t) {
  const now = Math.floor(Date.now() / 1000), ctr = Math.floor(now / t.period);
  const msg = new Uint8Array(8); new DataView(msg.buffer).setUint32(0, Math.floor(ctr / 2 ** 32)); new DataView(msg.buffer).setUint32(4, ctr >>> 0);
  const k = await crypto.subtle.importKey("raw", t.secret, { name: "HMAC", hash: t.alg }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", k, msg));
  const o = mac[mac.length - 1] & 15;
  const bin = ((mac[o] & 127) << 24) | (mac[o + 1] << 16) | (mac[o + 2] << 8) | mac[o + 3];
  return { code: String(bin % 10 ** t.digits).padStart(t.digits, "0"), seconds: t.period - (now % t.period) };
}

// ---------- password generator (same rules as the apps) ----------
let words = null;
const uniform = (n) => { const lim = 2 ** 32 - (2 ** 32 % n); for (;;) { const v = crypto.getRandomValues(new Uint32Array(1))[0]; if (v < lim) return v % n; } };
async function generate(o) {
  const style = o.style === "Words" ? "Words" : "Characters", symbols = o.symbols !== "0", digits = o.digits !== "0";
  if (style === "Words") {
    words ||= (await (await fetch(chrome.runtime.getURL("wordlist.txt"))).text()).split(/\r?\n/).filter(Boolean);
    const n = Math.min(10, Math.max(3, parseInt(o.words) || 5));
    const parts = Array.from({ length: n }, () => words[uniform(words.length)]);
    let any = false;
    parts.forEach((w, i) => { if (uniform(2)) { parts[i] = w[0].toUpperCase() + w.slice(1); any = true; } });
    if (!any) { const i = uniform(n); parts[i] = parts[i][0].toUpperCase() + parts[i].slice(1); }
    if (digits) parts.splice(1 + uniform(parts.length - 1), 0, String(uniform(10)));
    let out = parts.join("-");
    if (symbols) out += "!#$%&*+=?@"[uniform(10)];
    return out;
  }
  const pools = ["abcdefghijkmnopqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ"];
  if (digits) pools.push("23456789");
  if (symbols) pools.push("!#$%&*+-=?@^_");
  const all = pools.join(""), n = Math.min(64, Math.max(8, parseInt(o.length) || 20));
  const chars = pools.map((p) => p[uniform(p.length)]);
  while (chars.length < n) chars.push(all[uniform(all.length)]);
  for (let i = chars.length - 1; i > 0; i--) { const j = uniform(i + 1); [chars[i], chars[j]] = [chars[j], chars[i]]; }
  return chars.join("");
}
