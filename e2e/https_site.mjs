// Local HTTPS fixture for Chrome tests. The throwaway certificate is removed on close.
import https from "node:https";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

export async function createSecureSite(port) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "vault-test-tls-"));
  const key = path.join(temp, "key.pem"), cert = path.join(temp, "cert.pem");
  const made = spawnSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
    "-keyout", key, "-out", cert, "-subj", "/CN=login.example.test"], { stdio: "ignore" });
  if (made.status !== 0) { fs.rmSync(temp, { recursive: true, force: true }); throw new Error("Could not make local test certificate"); }
  const site = path.join(path.dirname(fileURLToPath(import.meta.url)), "site");
  const server = https.createServer({ key: fs.readFileSync(key), cert: fs.readFileSync(cert) }, (req, res) => {
    const file = path.join(site, path.basename(new URL(req.url, "https://local.test").pathname));
    fs.readFile(file, (err, data) => {
      if (err) { res.writeHead(404); res.end("Not found"); return; }
      res.writeHead(200, { "content-type": "text/html; charset=utf-8" }); res.end(data);
    });
  });
  try { await new Promise((resolve, reject) => server.once("error", reject).listen(port, "127.0.0.1", resolve)); }
  catch (e) { fs.rmSync(temp, { recursive: true, force: true }); throw e; }
  return { close: () => new Promise((resolve) => server.close(() => { fs.rmSync(temp, { recursive: true, force: true }); resolve(); })) };
}
