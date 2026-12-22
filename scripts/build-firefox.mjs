// Builds the Firefox version of the Vault extension from chrome-extension/ (same code, Firefox
// manifest). Output: build/firefox-extension/ and build/vault-firefox.zip.
//   node scripts/build-firefox.mjs
// Firefox differences: an add-on ID instead of Chrome's key, a background page instead of a
// service worker (it empties the clipboard itself, so no offscreen page), and no Chrome-only keys.
import { cpSync, rmSync, readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const src = join(root, "chrome-extension");
const out = join(root, "build", "firefox-extension");
export const FIREFOX_ID = "vault@damediaco.com";

export function firefoxManifest(m) {
  const f = structuredClone(m);
  delete f.key;
  delete f.minimum_chrome_version;
  f.permissions = f.permissions.filter((p) => p !== "offscreen");
  f.background = { scripts: ["background.js"], type: "module" };
  f.browser_specific_settings = {
    gecko: { id: FIREFOX_ID, strict_min_version: "128.0", data_collection_permissions: { required: ["none"] } },
  };
  f.description = f.description.replace("Vault, linked", "Vault, linked");
  return f;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  rmSync(out, { recursive: true, force: true });
  mkdirSync(dirname(out), { recursive: true });
  cpSync(src, out, { recursive: true, filter: (p) => !/(offscreen\.(html|js)|README\.md|\.DS_Store)$/.test(p) });
  const m = JSON.parse(readFileSync(join(src, "manifest.json"), "utf8"));
  writeFileSync(join(out, "manifest.json"), JSON.stringify(firefoxManifest(m), null, 2) + "\n");
  const zip = join(root, "build", "vault-firefox.zip");
  rmSync(zip, { force: true });
  execFileSync("/usr/bin/zip", ["-qr", "-X", zip, "."], { cwd: out });
  console.log(`Built ${out}\nand ${zip}`);
}
