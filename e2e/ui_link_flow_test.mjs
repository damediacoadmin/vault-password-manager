// iPhone link screens in the simulator, end to end against the local Worker.
// Starts a Mac test requester (Debug Mac build, test namespace "b", no window), passes its QR to the
// XCUITests in VaultUITests, compares the match number the iPhone shows with the Mac's and clicks
// They Match for the Mac only when they agree, approves the simulator's Face ID prompt, and checks that
// the Mac saved the vault and lists its logins. Nothing is typed on either side. Needs: npx wrangler dev --local --port 8787, a booted iOS 27.0 simulator
// with Face ID enrolled (VAULT_UI_SIM), and the Debug Mac app (VAULT_TEST_APP).
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const app = process.env.VAULT_TEST_APP;
const sim = process.env.VAULT_UI_SIM;
const dd = process.env.VAULT_UI_DD || path.join(root, "build/link-dd");
assert.ok(app && sim, "set VAULT_TEST_APP and VAULT_UI_SIM");
const sync = "http://127.0.0.1:8787/vault-sync/";
const health = await fetch(`${sync}link/${"0".repeat(32)}`).catch(() => null);
assert.equal(health?.status, 404, "start npx wrangler dev --local --port 8787 first");

const env = { ...process.env, VAULT_TEST_MODE: "1", VAULT_TEST_SYNC_URL: `${sync}v/`, VAULT_TEST_SLOT: "b" };
execFileSync(app, [], { env: { ...env, VAULT_TEST_CLEANUP: "1" } });
const matchFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "vault-ui-link-")), "match");
const mac = spawn(app, [], { env: { ...env, VAULT_TEST_LINK_MAC_START: "1", VAULT_TEST_LINK_POLL_SECONDS: "1500",
                                    VAULT_TEST_LINK_MATCH_FILE: matchFile } });
let out = "";
mac.stdout.on("data", (d) => { out += d; });
const macDone = new Promise((resolve) => mac.on("exit", () => resolve(out)));
for (let i = 0; i < 100 && !/QR \S+/.test(out); i++) await new Promise((r) => setTimeout(r, 100));
const qr = out.match(/QR (\S+)/)?.[1];
assert.ok(qr, out);

const ecdh = crypto.createECDH("prime256v1"); ecdh.generateKeys();
const chromeQR = `vault-link:${crypto.randomBytes(16).toString("hex")}.${ecdh.getPublicKey().toString("base64url")}`;

// Approve any Face ID prompt while the tests run.
execFileSync("xcrun", ["simctl", "spawn", sim, "notifyutil", "-s", "com.apple.BiometricKit.enrollmentChanged", "1"]);
execFileSync("xcrun", ["simctl", "spawn", sim, "notifyutil", "-p", "com.apple.BiometricKit.enrollmentChanged"]);
const faceID = setInterval(() => {
  spawn("xcrun", ["simctl", "spawn", sim, "notifyutil", "-p", "com.apple.BiometricKit_Sim.pearl.match"]).on("error", () => {});
}, 1500);

// Only the link flow tests (the scheme also holds the slower accessibility and speed tests).
const picked = (process.env.VAULT_UI_ONLY || "").split(",").filter(Boolean).map((t) => `-only-testing:VaultUITests/LinkFlowUITests/${t}`);
const only = picked.length ? picked : ["-only-testing:VaultUITests/LinkFlowUITests"];
// Run xcodebuild without blocking, so the Face ID timer above keeps firing.
const { log, code } = await new Promise((resolve) => {
  const x = spawn("xcodebuild", ["test-without-building", "-project", path.join(root, "Vault.xcodeproj"), "-scheme", "VaultUI",
    "-destination", `id=${sim}`, "-derivedDataPath", dd, ...only], {
    env: { ...process.env, TEST_RUNNER_VAULT_UI_SYNC_URL: `${sync}v/`, TEST_RUNNER_VAULT_UI_MAC_QR: qr,
           TEST_RUNNER_VAULT_UI_CHROME_QR: chromeQR },
    stdio: ["ignore", "pipe", "pipe"] });
  let text = "";
  // The person compares the two numbers; here the harness does, and clicks They Match on the Mac only
  // when the iPhone's number is the Mac's.
  const compare = () => {
    const phone = text.match(/PHONE_NUMBER (\d{3} \d{3})/)?.[1], macN = out.match(/NUMBER (\d{3} \d{3}) FROM/)?.[1];
    if (phone && macN && !fs.existsSync(matchFile)) {
      console.log(phone === macN ? `PASS  same number on both screens (${phone})` : `FAIL  iPhone ${phone}, Mac ${macN}`);
      fs.writeFileSync(matchFile, phone === macN ? "match" : "cancel");
    }
  };
  x.stdout.on("data", (d) => { text += d; compare(); }); x.stderr.on("data", (d) => { text += d; });
  mac.stdout.on("data", compare);
  const kill = setTimeout(() => x.kill("SIGTERM"), 900_000);
  x.on("exit", (c) => { clearTimeout(kill); resolve({ log: text, code: c === 0 ? 0 : 1 }); });
});
clearInterval(faceID);
for (const l of log.split("\n")) if (/Test Case .*(passed|failed)|error: -\[|XCTAssert|Executed/.test(l)) console.log(l.trim());
const macWait = Date.now();
while (!/JOINED|ERROR|TIMEOUT|CANCELLED/.test(out) && Date.now() - macWait < 30_000) await new Promise((r) => setTimeout(r, 200));
const received = /JOINED .* items=[1-9]/.test(out) && !/STORED_BEFORE_MATCH/.test(out) && /MATCHED/.test(out);
console.log(received ? `PASS  the Mac saved the vault after They Match and lists ${out.match(/ITEM /g)?.length ?? 0} logins`
                     : `INFO  the Mac did not finish: ${out.replace(/QR \S+/g, "").trim()}`);
if (/STORED_BEFORE_MATCH/.test(out)) console.log("FAIL  the Mac stored something before They Match");
mac.kill("SIGTERM"); await macDone;
fs.rmSync(path.dirname(matchFile), { recursive: true, force: true });
execFileSync(app, [], { env: { ...env, VAULT_TEST_CLEANUP: "1" } });
process.exit(code || ((process.env.VAULT_UI_ONLY || "").includes("Mac") || !process.env.VAULT_UI_ONLY ? (received ? 0 : 1) : 0));
