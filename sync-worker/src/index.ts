// Vault sync: stores scrambled vault blobs only. The server never sees a password or a key.
//   GET  /vault-sync/v/:id/envelope   -> recovery-code wrap only (needed to join a new device)
//   GET  /vault-sync/v/:id            -> { version, payload } (Bearer token required)
//   PUT  /vault-sync/v/:id            -> body { version, payload, envelope, tokenHash? } (Bearer token required)
//   DELETE /vault-sync/v/:id          -> retire an old sync identity at an expected version (Bearer token required)
//   PUT  /vault-sync/link/:channel    -> one sealed hand-off from the iPhone to a browser being linked (max 4 KB, 10 min)
//   GET  /vault-sync/link/:channel    -> returns that hand-off once, then deletes it (404 until it arrives)
// The link hand-off is sealed to a key that only the waiting browser holds, so the server cannot read it.
//
// Limits (no paid products needed, all in Durable Objects):
//   - per vault, after the password is checked: 120 requests a minute
//   - per vault, everything without a valid password (the envelope, wrong passwords): 20 a minute,
//     counted separately, so a flood of envelope reads cannot lock out the vault's own devices
//   - per link channel: 120 requests a minute
//   - per client IP (cf-connecting-ip): 30 new vaults an hour and 100 a day, 60 new link channels an hour
//   - bodies: 6 MiB for a vault, 4 KB for a link hand-off
// Link channels delete themselves 10 minutes after they are written (a Durable Object alarm).
import { DurableObject } from "cloudflare:workers";

interface Env { VAULTS: DurableObjectNamespace<VaultBox> }

const MAX = 6 * 1024 * 1024;
const LIMITS = {
  authed: { n: 120, ms: 60_000 },      // per vault, valid password
  anon: { n: 20, ms: 60_000 },         // per vault, envelope reads and wrong passwords
  link: { n: 120, ms: 60_000 },        // per link channel
  ipVaultHour: { n: 30, ms: 3_600_000 },
  ipVaultDay: { n: 100, ms: 86_400_000 },
  ipLinkHour: { n: 60, ms: 3_600_000 },
};
type Bucket = keyof typeof LIMITS;
const headers = { "content-type": "application/json", "cache-control": "no-store", "x-content-type-options": "nosniff" };
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers });

async function boundedBody(req: Request, max: number): Promise<string | null> {
  if (!req.body) return "";
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > max) { await reader.cancel(); return null; }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const body = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { body.set(chunk, offset); offset += chunk.byteLength; }
  return new TextDecoder().decode(body);
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    const l = url.pathname.match(/^\/vault-sync\/link\/([a-f0-9]{32})$/);
    if (l) {
      if (Number(req.headers.get("content-length") ?? "0") > 4096) return json({ error: "too large" }, 413);
      const body = req.method === "PUT" ? await boundedBody(req, 4096) : "";
      if (body === null) return json({ error: "too large" }, 413);
      const box = env.VAULTS.get(env.VAULTS.idFromName("link:" + l[1]));
      return box.link(req.method, body, clientIP(req));
    }
    const m = url.pathname.match(/^\/vault-sync\/v\/([a-f0-9]{32})(\/envelope)?$/);
    if (!m) return json({ error: "not found" }, 404);
    const len = Number(req.headers.get("content-length") ?? "0");
    if (len > MAX) return json({ error: "too large" }, 413);
    const body = req.method === "PUT" ? await boundedBody(req, MAX)
      : req.method === "DELETE" ? await boundedBody(req, 128) : "";
    if (body === null) return json({ error: "too large" }, 413);
    const stub = env.VAULTS.get(env.VAULTS.idFromName(m[1]));
    return stub.handle(req.method, !!m[2], req.headers.get("authorization") ?? "", body, clientIP(req));
  },
};

// Cloudflare sets this header on every request and overwrites any value the client sends.
function clientIP(req: Request): string {
  return req.headers.get("cf-connecting-ip") ?? "unknown";
}

async function sha256(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function sameHex(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let x = 0;
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return x === 0;
}

// Strip legacy password wraps on reads as well as new writes. A leaked sync code must
// not yield an offline master-password verifier, even for a vault stored before this change.
function recoveryEnvelope(encoded: string): string | null {
  try {
    const e = JSON.parse(atob(encoded)) as Record<string, unknown>;
    if (e.version !== 1 || typeof e.salt !== "string" || typeof e.recoveryWrap !== "string" ||
        atob(e.salt).length !== 16 || atob(e.recoveryWrap).length !== 60) return null;
    return btoa(JSON.stringify({ version: 1, salt: e.salt, recoveryWrap: e.recoveryWrap }));
  } catch { return null; }
}

export class VaultBox extends DurableObject<Env> {
  private sql = this.ctx.storage.sql;
  private ready = false;

  private rateTable() {
    this.sql.exec(`CREATE TABLE IF NOT EXISTS rate (bucket TEXT NOT NULL, t INTEGER NOT NULL)`);
  }

  private init() {
    if (this.ready) return;
    this.rateTable();
    this.sql.exec(`DROP TABLE IF EXISTS hits`);   // the old single counter, replaced by rate
    this.sql.exec(`CREATE TABLE IF NOT EXISTS box (k INTEGER PRIMARY KEY CHECK (k = 1), token_hash TEXT NOT NULL,
      version INTEGER NOT NULL, payload TEXT NOT NULL, envelope TEXT NOT NULL, updated INTEGER NOT NULL)`);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS retired (k INTEGER PRIMARY KEY CHECK (k = 1), at INTEGER NOT NULL)`);
    this.ready = true;
  }

  private row() {
    const r = this.sql.exec(`SELECT token_hash, version, payload, envelope FROM box WHERE k = 1`).toArray();
    return r[0] as { token_hash: string; version: number; payload: string; envelope: string } | undefined;
  }

  // Sliding-window counter. Returns true when the bucket is full; otherwise counts this request.
  private limited(bucket: Bucket): boolean {
    const { n: max, ms } = LIMITS[bucket];
    const now = Date.now();
    this.sql.exec(`DELETE FROM rate WHERE bucket = ? AND t < ?`, bucket, now - ms);
    const n = (this.sql.exec(`SELECT COUNT(*) AS n FROM rate WHERE bucket = ?`, bucket).one() as { n: number }).n;
    if (n >= max) return true;
    this.sql.exec(`INSERT INTO rate (bucket, t) VALUES (?, ?)`, bucket, now);
    return false;
  }

  // Per-client-IP budget, kept in a Durable Object of its own ("ip:<address>"). It deletes itself a
  // day after its last use.
  async allowIP(buckets: Bucket[]): Promise<boolean> {
    this.rateTable();
    await this.ctx.storage.put("role", "ip");
    await this.ctx.storage.setAlarm(Date.now() + 86_400_000);
    for (const b of buckets) {
      const { n: max, ms } = LIMITS[b];
      const n = (this.sql.exec(`SELECT COUNT(*) AS n FROM rate WHERE bucket = ? AND t >= ?`, b, Date.now() - ms).one() as { n: number }).n;
      if (n >= max) return false;
    }
    for (const b of buckets) this.limited(b);
    return true;
  }

  private ipAllows(ip: string, buckets: Bucket[]): Promise<boolean> {
    return this.env.VAULTS.get(this.env.VAULTS.idFromName("ip:" + ip)).allowIP(buckets);
  }

  // Link channels and IP counters remove themselves. Vaults never get an alarm.
  async alarm(): Promise<void> {
    const role = await this.ctx.storage.get<string>("role");
    if (role === "link" || role === "ip") await this.ctx.storage.deleteAll();
  }

  // One-time hand-off box used to link a new browser. Written once, read once, gone after 10 minutes.
  async link(method: string, body: string, ip: string): Promise<Response> {
    this.sql.exec(`CREATE TABLE IF NOT EXISTS link (k INTEGER PRIMARY KEY CHECK (k = 1), body TEXT NOT NULL, expires INTEGER NOT NULL)`);
    this.rateTable();
    if (this.limited("link")) return json({ error: "slow down" }, 429);
    this.sql.exec(`DELETE FROM link WHERE expires < ?`, Date.now());
    if (method === "PUT") {
      let b: { pub?: unknown; box?: unknown };
      try { b = JSON.parse(body); } catch { return json({ error: "bad json" }, 400); }
      if (typeof b.pub !== "string" || typeof b.box !== "string") return json({ error: "bad body" }, 400);
      const taken = this.sql.exec(`SELECT k FROM link WHERE k = 1`).toArray().length > 0;
      if (taken) return json({ error: "already used" }, 409);
      if (!(await this.ipAllows(ip, ["ipLinkHour"]))) return json({ error: "too many new links from this network" }, 429);
      const expires = Date.now() + 10 * 60_000;
      this.sql.exec(`INSERT INTO link (k, body, expires) VALUES (1, ?, ?)`, JSON.stringify({ pub: b.pub, box: b.box }), expires);
      await this.ctx.storage.put("role", "link");
      await this.ctx.storage.setAlarm(expires);
      return json({ ok: true });
    }
    if (method === "GET") {
      const r = this.sql.exec(`SELECT body FROM link WHERE k = 1`).toArray()[0] as { body: string } | undefined;
      if (!r) return json({ error: "waiting" }, 404);
      this.sql.exec(`DELETE FROM link WHERE k = 1`);
      return new Response(r.body, { headers });
    }
    return json({ error: "method" }, 405);
  }

  async handle(method: string, envelopeOnly: boolean, auth: string, body: string, ip: string): Promise<Response> {
    this.init();
    if (this.sql.exec(`SELECT k FROM retired WHERE k = 1`).toArray().length) {
      if (this.limited("anon")) return json({ error: "slow down" }, 429);
      this.sql.exec(`DELETE FROM box WHERE k = 1`);
      return json({ error: "retired" }, 410);
    }
    const row = this.row();
    const published = row ? recoveryEnvelope(row.envelope) : null;
    if (row && published && published !== row.envelope) {
      this.sql.exec(`UPDATE box SET envelope = ? WHERE k = 1`, published);
    }
    if (method === "GET" && envelopeOnly) {
      if (this.limited("anon")) return json({ error: "slow down" }, 429);
      if (!row) return json({ error: "no vault" }, 404);
      return published ? json({ envelope: published }) : json({ error: "corrupt envelope" }, 500);
    }

    const token = auth.startsWith("Bearer ") ? auth.slice(7) : "";
    const hash = token.length >= 32 ? await sha256(token) : "";
    // Requests without the vault's password share the small "anon" budget; the vault's own devices
    // get their own, larger one, so nobody else can use up theirs.
    const authed = !!row && hash !== "" && sameHex(hash, row.token_hash);
    if (this.limited(authed ? "authed" : "anon")) return json({ error: "slow down" }, 429);
    if (!hash) return json({ error: "unauthorized" }, 401);

    if (method === "DELETE" && !envelopeOnly) {
      if (!row) return json({ error: "no vault" }, 404);
      if (!sameHex(hash, row.token_hash)) return json({ error: "unauthorized" }, 401);
      let expected: { version?: unknown };
      try { expected = JSON.parse(body); } catch { return json({ error: "bad json" }, 400); }
      if (!Number.isSafeInteger(expected.version) || (expected.version as number) < 1) return json({ error: "bad version" }, 400);
      if (expected.version !== row.version) return json({ error: "conflict", version: row.version }, 409);
      // The tombstone must survive forever so an old device cannot recreate this identity.
      this.sql.exec(`INSERT INTO retired (k, at) VALUES (1, ?)`, Date.now());
      this.sql.exec(`DELETE FROM box WHERE k = 1`);
      return json({ retired: true });
    }

    if (method === "GET") {
      if (!row) return json({ error: "no vault" }, 404);
      if (!sameHex(hash, row.token_hash)) return json({ error: "unauthorized" }, 401);
      return json({ version: row.version, payload: row.payload });
    }
    if (method !== "PUT") return json({ error: "method" }, 405);

    let b: { version: number; payload: string; envelope: string };
    try { b = JSON.parse(body); } catch { return json({ error: "bad json" }, 400); }
    if (typeof b.payload !== "string" || typeof b.envelope !== "string" || typeof b.version !== "number") return json({ error: "bad body" }, 400);
    const envelope = recoveryEnvelope(b.envelope);
    if (!envelope) return json({ error: "bad envelope" }, 400);

    if (!row) {
      if (!(await this.ipAllows(ip, ["ipVaultHour", "ipVaultDay"]))) return json({ error: "too many new vaults from this network" }, 429);
      this.sql.exec(`INSERT INTO box (k, token_hash, version, payload, envelope, updated) VALUES (1, ?, 1, ?, ?, ?)`, hash, b.payload, envelope, Date.now());
      return json({ version: 1 });
    }
    if (!sameHex(hash, row.token_hash)) return json({ error: "unauthorized" }, 401);
    if (b.version !== row.version) return json({ error: "conflict", version: row.version, payload: row.payload }, 409);
    const v = row.version + 1;
    this.sql.exec(`UPDATE box SET version = ?, payload = ?, envelope = ?, updated = ? WHERE k = 1`, v, b.payload, envelope, Date.now());
    return json({ version: v });
  }
}
