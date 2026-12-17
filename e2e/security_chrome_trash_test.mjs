// Chrome follows the apps' Trash rules when it merges a synced vault: a trashed item stays trashed,
// restoring wins when it is newer, and items trashed more than 30 days ago are deleted for good.
// Pure merge checks on synthetic items, no network.
import assert from "node:assert/strict";
globalThis.chrome = { storage: { local: { async get() { return {}; }, async set() {} },
  session: { async get() { return {}; }, async set() {}, async remove() {}, async setAccessLevel() {} } } };
const { merge } = await import("../chrome-extension/local.js");

const now = Date.now() / 1000, day = 86400;
const item = (id, extra = {}) => ({ id, kind: "login", title: id, username: "u", password: "p", urls: ["https://example.test"],
  created: now - 100 * day, modified: now - 50 * day, history: [], ...extra });
let checks = 0;
const ok = (name) => { checks++; console.log(`PASS ${name}`); };

{
  const a = { items: [item("A")] };
  const b = { items: [item("A", { trashed: now - day, modified: now - day })] };
  const m = merge(a, b);
  assert.equal(m.items.length, 1);
  assert.ok(m.items[0].trashed, "the newer trash move wins");
  ok("trash move syncs into Chrome");
}
{
  const a = { items: [item("A", { trashed: now - 2 * day, modified: now - 2 * day })] };
  const b = { items: [item("A", { modified: now - day })] };
  assert.equal(merge(a, b).items[0].trashed, undefined, "a newer restore wins");
  ok("restore syncs into Chrome");
}
{
  const a = { items: [item("Old", { trashed: now - 31 * day, modified: now - 31 * day }), item("Keep", { trashed: now - 29 * day, modified: now - 29 * day })] };
  const m = merge(a, { items: [] });
  assert.deepEqual(m.items.map((i) => i.id), ["Keep"]);
  assert.ok(m.deleted && m.deleted.Old >= now - 5, "expired trash becomes a deletion marker");
  ok("trash older than 30 days is deleted for good");
}
{
  const m = merge({ items: [item("X", { history: Array.from({ length: 30 }, (_, i) => ({ password: `old${i}`, changed: now })) })] }, { items: [] });
  assert.equal(m.items[0].history.length, 20);
  ok("old passwords capped at 20");
}
console.log(`${checks}/4 checks passed`);
