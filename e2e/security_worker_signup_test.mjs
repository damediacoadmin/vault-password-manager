// Optional sign-up code. Start the worker with one:
// `npx wrangler dev --local --port 8787 --var SIGNUP_CODE:test-signup-code`, then run this file.
// With the code set, only a device that sends it can create a new vault; vaults that exist keep
// syncing without it. (Without SIGNUP_CODE, every other worker test shows creation stays open.)
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";

const root = "http://127.0.0.1:8787/vault-sync";
const CODE = "test-signup-code";
const headers = (t, code) => ({ authorization: `Bearer ${t}`, "content-type": "application/json", ...(code === undefined ? {} : { "x-vault-signup": code }) });
const envelope = () => Buffer.from(JSON.stringify({ version: 1, salt: randomBytes(16).toString("base64"),
  recoveryWrap: randomBytes(60).toString("base64") })).toString("base64");
const put = (id, t, code, version = 0) => fetch(`${root}/v/${id}`, { method: "PUT", headers: headers(t, code),
  body: JSON.stringify({ version, payload: "sealed", envelope: envelope() }) });

const id = randomBytes(16).toString("hex"), token = randomBytes(32).toString("hex");
const results = [];
const check = (name, ok, detail = "") => results.push(`${ok ? "PASS" : "FAIL"}  ${name}${detail ? "  " + detail : ""}`);

let r = await put(id, token);
check("new vault without the code is refused", r.status === 403, String(r.status));
r = await put(id, token, "wrong-code");
check("new vault with a wrong code is refused", r.status === 403, String(r.status));
check("nothing was stored", (await fetch(`${root}/v/${id}`, { headers: headers(token) })).status === 404);
r = await put(id, token, CODE);
check("new vault with the code is created", r.status === 200, String(r.status));
r = await put(id, token, undefined, 1);
check("an existing vault keeps syncing without the code", r.status === 200 && (await r.json()).version === 2);
check("and can be read without it", (await fetch(`${root}/v/${id}`, { headers: headers(token) })).status === 200);
check("its recovery wrap is still served", (await fetch(`${root}/v/${id}/envelope`)).status === 200);

console.log(results.join("\n"));
assert.ok(results.every((l) => l.startsWith("PASS")));
