# End-to-end tests

All tests use a throwaway test vault (Debug build, `VAULT_TEST_MODE=1`, separate Keychain
namespace and socket folder). They never read or change a real vault.

Build first: `xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Debug -derivedDataPath build/security-audit-dd build`

- `python3 e2e/ai_agent_test.py`: the AI agent connection (vault-mcp over MCP to the Mac app):
  approve, deny, Touch ID failure, never-share logins, 15-minute window, hourly cap, socket checks.
- `VAULT_TEST_MODE=1 CFT=<Chrome for Testing binary> node e2e/chrome_mac_test.mjs`: Chrome
  extension through the Mac app: pairing, fill, generate, save, update, two-step sign-in, 2FA, lock.
- `CFT=<Chrome for Testing binary> node e2e/chrome_iphone_link_test.mjs`: link Chrome by QR code
  (the Debug Mac app plays the iPhone) against a local worker on port 8787: sync both ways, lock, unlock.

Start the worker from `sync-worker/` with `npx wrangler dev --local --port 8787` before the iPhone-link test.
The local security regressions `security_envelope_test.mjs`, `security_link_hijack_test.mjs`,
`security_link_roundtrip_test.mjs`, `security_native_join_test.mjs`, and
`security_worker_size_test.mjs` also use this Worker. Run `security_rollback_test.mjs`
and `security_rotation_test.mjs` against the same local Worker to verify replay
handling, key rotation, recovery-code replacement, conditional retirement, and
crash recovery. `security_delete_copy_test.mjs` checks that "Delete synced copy" removes the
server copy, turns sync off and keeps the items on the device. `security_chrome_rollback_test.mjs` mocks fetch and never reaches
the network. The native tests use a Debug
`VAULT_TEST_MODE=1` vault and clean it up with `VAULT_TEST_CLEANUP=1`.
The Chrome tests use a temporary local HTTPS certificate and need `playwright-core` on `NODE_PATH` and Chrome for Testing
(https://googlechromelabs.github.io/chrome-for-testing/). Afterwards, wipe the test vault with
`VAULT_TEST_MODE=1 VAULT_TEST_CLEANUP=1 build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault`.
