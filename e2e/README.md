# End-to-end tests

All tests use a throwaway test vault (Debug build, `VAULT_TEST_MODE=1`, separate Keychain
namespace and socket folder). They never read or change a real vault.

Build first: `xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Debug -derivedDataPath build/security-audit-dd build`

- `python3 e2e/ai_agent_test.py`: the AI agent connection (vault-mcp over MCP to the Mac app):
  off for a fresh vault, reading as text off by default, approve, deny, Touch ID failure, never-share
  logins, no time window for reading as text, hourly cap, socket checks, no secret in fill answers.
- `python3 e2e/mac_clipboard_test.py`: Mac clipboard on a private test clipboard: concealed, cleared by the
  Vault app after the copying process (like the AutoFill extension) quit, later copies left alone.
- `python3 e2e/security_ai_grant_test.py`: a time-window grant covers one helper process and one site.
- `VAULT_TEST_MODE=1 CFT=<Chrome for Testing binary> node e2e/ai_fill_chrome_test.mjs`: fill_login end to
  end (MCP helper, Mac app, Chrome extension): fills the open tab, refuses another site, never returns a secret.
- `VAULT_TEST_MODE=1 CFT=<Chrome for Testing binary> node e2e/chrome_mac_test.mjs`: Chrome
  extension through the Mac app: pairing, fill, generate, save, update, two-step sign-in, 2FA, lock.
- `CFT=<Chrome for Testing binary> node e2e/chrome_clipboard_test.mjs`: permissions, and the clipboard is
  cleared by the background alarm with the popup closed. No vault needed.
- `node e2e/security_chrome_trash_test.mjs` and `node e2e/security_chrome_fields_test.mjs`: Chrome's merge keeps
  the Trash (and deletes items trashed over 30 days ago), keeps custom fields and unknown keys, and fill never
  reads custom fields. Pure checks, no network.
- `scripts/test-all.sh` (from the repo root) runs all of the tests on this page plus the iOS unit tests, with its
  own local worker, and lists what it skipped and why.
- `node e2e/security_chrome_site_test.mjs`: iPhone mode 2FA codes only for the page's own site; popup copy
  on a new tab or a non-https page asks for the master password. Mocked, no network.
- `node scripts/build-firefox.mjs && node e2e/firefox_iphone_link_test.mjs`: the Firefox build, in a throwaway
  Firefox profile (add-on loaded temporarily over WebDriver BiDi, no driver download): QR link with the Debug Mac
  app as the iPhone, fill, generate, save, update, lock, wrong and right master password. Needs the local worker.
- `node e2e/security_worker_files_test.mjs`: sealed file chunks on the worker: only the vault's own devices,
  written once, size limit, list, delete, and gone when the vault is retired. Needs the local worker.
- `CFT=<Chrome for Testing binary> node e2e/chrome_iphone_link_test.mjs`: link Chrome by QR code
  (the Debug Mac app plays the iPhone) against a local worker on port 8787: sync both ways, lock, unlock.

Start the worker from `sync-worker/` with `npx wrangler dev --local --port 8787` before the iPhone-link test.
Its sync URL is `http://127.0.0.1:8787/vault-sync/v/` (it must end in `/vault-sync/v/`; test mode refuses any other
URL and any host other than loopback). The scripts pass it to the app as `VAULT_TEST_SYNC_URL`.
The iOS unit tests need the same worker and URL: run them with `TEST_RUNNER_VAULT_TEST_MODE=1` and
`TEST_RUNNER_VAULT_TEST_SYNC_URL=http://127.0.0.1:8787/vault-sync/v/` set for `xcodebuild test`.
The local security regressions `security_envelope_test.mjs`, `security_link_hijack_test.mjs`,
`security_link_roundtrip_test.mjs`, `security_native_join_test.mjs`, `security_mac_link_test.mjs` (Mac QR linking, run as two test devices with `VAULT_TEST_SLOT`), `security_chrome_scan_link_test.mjs` (Chrome scan-only linking against the Swift sender),
`security_worker_size_test.mjs` and `security_worker_limits_test.mjs` (envelope floods do not block a
vault's own devices; new vaults and link channels limited per client IP) also use this Worker. The
per-IP limit counts 127.0.0.1 for every local test, so restart the worker with a clean `.wrangler`
folder if a long series of runs reaches 30 new vaults within an hour. Run `security_rollback_test.mjs`
and `security_rotation_test.mjs` against the same local Worker to verify replay
handling, key rotation, recovery-code replacement, conditional retirement, and
crash recovery. `security_delete_copy_test.mjs` checks that "Delete synced copy" removes the
server copy, turns sync off and keeps the items on the device. `security_chrome_rollback_test.mjs` and `security_chrome_master_tries_test.mjs` (wrong-try limit and
master password change) mock fetch and never reach the network. The native tests use a Debug
`VAULT_TEST_MODE=1` vault and clean it up with `VAULT_TEST_CLEANUP=1`.
The Chrome tests use a temporary local HTTPS certificate and need `playwright-core` on `NODE_PATH` and Chrome for Testing
(https://googlechromelabs.github.io/chrome-for-testing/). Afterwards, wipe the test vault with
`VAULT_TEST_MODE=1 VAULT_TEST_CLEANUP=1 build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault`.

## iPhone link screens (UI test)

`ui_link_flow_test.mjs` drives the real iPhone screens in an iOS 27.0 simulator with XCUITest
(`VaultUITests`, scheme `VaultUI`). The camera is replaced by the Debug-only `-scan TEXT` launch
argument, which feeds TEXT through the scanner's own checks. It covers Link a Mac (scan, the same match number on both
sides with nothing to type, They Match and Face ID, and the test Mac saving the vault and listing its
logins only after its own They Match), Link Chrome, an
unusable code, a sync code on the link screen, Join a vault and the authenticator scanner.

    xcodebuild build-for-testing -scheme VaultUI -destination id=$SIM -derivedDataPath build/link-dd
    VAULT_TEST_APP=<Debug Mac Vault binary> VAULT_UI_SIM=$SIM node e2e/ui_link_flow_test.mjs

## Unused vaults expire (worker)

`security_worker_expiry_test.mjs` checks that a vault nobody uses is deleted with its files, and that
a vault in use stays. It needs the worker started with a short "unused" time instead of 400 days:

```bash
cd sync-worker && npx wrangler dev --local --port 8787 --var TEST_UNUSED_MS:8000
```

## Sign-up code (worker)

`security_worker_signup_test.mjs` checks that, with a sign-up code set, a new vault needs the code
and an existing vault keeps syncing without it. Start the worker with a code first:

```bash
cd sync-worker && npx wrangler dev --local --port 8787 --var SIGNUP_CODE:test-signup-code
```
