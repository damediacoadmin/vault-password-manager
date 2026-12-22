// A small WebDriver BiDi client for Firefox, enough to load the Vault extension as a temporary
// add-on in a throwaway profile and drive its pages. Firefox speaks BiDi itself when started with
// --remote-debugging-port, so no driver download is needed.
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export async function launchFirefox({ binary = "/Applications/Firefox.app/Contents/MacOS/firefox", port = 9333, prefs = {}, headless = true } = {}) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vault-firefox-profile-"));
  const all = {
    "browser.shell.checkDefaultBrowser": false, "datareporting.policy.dataSubmissionEnabled": false,
    "toolkit.telemetry.enabled": false, "app.update.enabled": false, "browser.startup.homepage_override.mstone": "ignore",
    "extensions.autoDisableScopes": 0, "extensions.enabledScopes": 5, "xpinstall.signatures.required": false,
    "remote.prefs.recommended": true, ...prefs,
  };
  fs.writeFileSync(path.join(profile, "user.js"), Object.entries(all).map(([k, v]) => `user_pref(${JSON.stringify(k)}, ${JSON.stringify(v)});`).join("\n"));
  const args = ["-no-remote", "-profile", profile, `--remote-debugging-port=${port}`, "--remote-allow-system-access"];
  if (headless) args.unshift("-headless");
  const proc = spawn(binary, args, { stdio: ["ignore", "pipe", "pipe"] });
  let log = ""; proc.stderr.on("data", (d) => { log += d; }); proc.stdout.on("data", (d) => { log += d; });
  let ws;
  for (let i = 0; i < 100 && !ws; i++) {
    await sleep(200);
    const m = log.match(/WebDriver BiDi listening on (ws:\/\/[^\s]+)/);
    if (m) ws = new WebSocket(`${m[1]}/session`);
  }
  if (!ws) { proc.kill(); throw new Error("Firefox did not start BiDi:\n" + log.slice(-2000)); }
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  let id = 0; const waiting = new Map(); const listeners = [];
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && waiting.has(m.id)) { const w = waiting.get(m.id); waiting.delete(m.id); m.type === "error" ? w.rej(new Error(`${m.error}: ${m.message}`)) : w.res(m.result); }
    else if (m.method) for (const l of listeners) l(m);
  };
  const send = (method, params = {}) => new Promise((res, rej) => { const n = ++id; waiting.set(n, { res, rej }); ws.send(JSON.stringify({ id: n, method, params })); });
  await send("session.new", { capabilities: { alwaysMatch: { acceptInsecureCerts: true } } });

  const ff = {
    send, log: () => log,
    on: (f) => listeners.push(f),
    async install(dir) { return (await send("webExtension.install", { extensionData: { type: "path", path: dir } })).extension; },
    async newTab(url) {
      const { context } = await send("browsingContext.create", { type: "tab" });
      if (url) await send("browsingContext.navigate", { context, url, wait: "complete" });
      return context;
    },
    async goto(context, url) { await send("browsingContext.navigate", { context, url, wait: "complete" }); },
    /** Runs a function in a page (or frame) and returns its JSON-able result. */
    async run(context, fn, ...args) {
      const r = await send("script.callFunction", {
        functionDeclaration: fn.toString(), target: { context }, awaitPromise: true, userActivation: true,
        arguments: args.map((a) => ({ type: "string", value: JSON.stringify(a) })),
      });
      if (r.type === "exception") throw new Error("page error: " + JSON.stringify(r.exceptionDetails?.text ?? r));
      return deserialize(r.result);
    },
    /** Waits until fn returns something truthy in the page. */
    async waitFor(context, fn, { timeout = 15000, args = [] } = {}) {
      const end = Date.now() + timeout;
      while (Date.now() < end) {
        try { const v = await ff.run(context, fn, ...args); if (v) return v; } catch { /* page still loading */ }
        await sleep(150);
      }
      throw new Error("timed out waiting for " + fn.toString().slice(0, 120));
    },
    /** The browsing contexts of frames inside a tab whose URL contains `part`. */
    async frame(context, part, { timeout = 10000 } = {}) {
      const end = Date.now() + timeout;
      while (Date.now() < end) {
        const { contexts } = await send("browsingContext.getTree", { root: context });
        const found = [];
        const walk = (c) => { if (c.url.includes(part)) found.push(c.context); (c.children || []).forEach(walk); };
        contexts.forEach(walk);
        if (found.length) return found[0];
        await sleep(150);
      }
      throw new Error("no frame " + part);
    },
    /** Real key presses and clicks through the browser (input.performActions), for trusted events. */
    async type(context, text) {
      await send("input.performActions", { context, actions: [{ type: "key", id: "kb", actions: [...text].flatMap((c) => [{ type: "keyDown", value: c }, { type: "keyUp", value: c }]) }] });
    },
    async close() {
      try { await send("browser.close"); } catch { /* closing */ }
      ws.close();
      await Promise.race([new Promise((r) => proc.on("exit", r)), sleep(5000)]);
      if (proc.exitCode === null) proc.kill("SIGKILL");
      fs.rmSync(profile, { recursive: true, force: true });
    },
  };
  return ff;
}

function deserialize(v) {
  if (!v) return v;
  switch (v.type) {
    case "undefined": case "null": return null;
    case "string": case "number": case "boolean": return v.value;
    case "array": return v.value.map(deserialize);
    case "object": return Object.fromEntries(v.value.map(([k, x]) => [typeof k === "string" ? k : deserialize(k), deserialize(x)]));
    default: return v.value ?? null;
  }
}
