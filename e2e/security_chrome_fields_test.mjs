// Chrome keeps custom fields (and keys it does not know) when it merges a synced vault, and never
// hands a field's value to a web page: fill returns only the user name, password and code.
// Pure checks on synthetic items, no network.
import assert from "node:assert/strict";
globalThis.chrome = { storage: { local: { async get() { return {}; }, async set() {} },
  session: { async get() { return {}; }, async set() {}, async remove() {}, async setAccessLevel() {} } } };
const { merge } = await import("../chrome-extension/local.js");

const now = Date.now() / 1000;
const item = (extra = {}) => ({ id: "A", kind: "login", title: "Bank", username: "u", password: "p", urls: ["https://bank.example.test"],
  created: now - 100, modified: now - 50, history: [], fields: [{ id: "F", label: "Security answer", value: "blue", secret: true }], ...extra });
let checks = 0;
const ok = (name) => { checks++; console.log(`PASS ${name}`); };

{
  const m = merge({ items: [item()] }, { items: [] });
  assert.deepEqual(m.items[0].fields, [{ id: "F", label: "Security answer", value: "blue", secret: true }]);
  ok("custom fields survive a merge");
}
{
  const m = merge({ items: [item({ futureKey: { x: 1 }, fields: [{ id: "F", label: "L", value: "v", secret: false, future: 2 }] })] }, { items: [] });
  assert.deepEqual(m.items[0].futureKey, { x: 1 });
  assert.equal(m.items[0].fields[0].future, 2);
  ok("keys Chrome does not know are kept, not dropped");
}
{
  const older = item({ modified: now - 80, fields: [] });
  const newer = item({ modified: now - 10, fields: [{ id: "G", label: "PIN", value: "1234", secret: true }] });
  assert.equal(merge({ items: [older] }, { items: [newer] }).items[0].fields[0].label, "PIN");
  ok("the newer copy's fields win");
}
{
  const src = await import("node:fs").then((fs) => fs.readFileSync(new URL("../chrome-extension/local.js", import.meta.url), "utf8"));
  const fill = src.slice(src.indexOf('case "fill"'), src.indexOf('case "code"'));
  assert.ok(fill.includes("const out = { ok: true, username: it.username, password: it.password }"));
  assert.ok(!/\bfields\b/.test(fill), "fill never reads custom fields");
  ok("fill sends only user name, password and code");
}
console.log(`${checks}/4 checks passed`);
