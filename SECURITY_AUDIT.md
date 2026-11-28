# Vault security audit

28 November 2026. Local `security-audit` branch. No production sync request, real Vault Keychain access, installed app data access, push, or deployment was part of this audit. All runtime vaults and passwords below were synthetic. Worker tests used `http://127.0.0.1:8787` with `npx wrangler dev --local --port 8787`. Native tests used Debug builds and `VAULT_TEST_MODE=1` where a vault was opened.

## Findings

### 1. A visible Chrome pairing QR could link an attacker-owned vault and expose passwords saved later | High | fixed

**Attacker:** A remote screenshare participant, nearby person, or camera that can read the pairing QR before the iPhone posts its response. The attacker needs no vault password or server account. Confidentiality of future Chrome saves is high; the precondition is observing the short-lived QR and winning the write race. Existing vault contents are not disclosed by this attack.

**Proof:** Start the local Worker, then run `node e2e/security_link_hijack_test.mjs`. The script calls the actual extension `linkStart()` and `linkPoll()` functions with only their sync URL changed to localhost. It parses the QR's channel and public key, creates an attacker-owned encrypted vault, seals that key to the browser public key, and writes the unauthenticated link box first. A second write, representing the real phone arriving later, gets HTTP 409. Before the fix, Chrome accepted the first box, and a newly saved synthetic password reached the attacker's vault. After the fix, the same script observes an unconfirmed handoff, no linked vault, no new password in the attacker's vault, and rejection of a wrong code. This was a local synthetic test, not a physical QR scan.

**Cause:** The old `chrome-extension/local.js` accepted any correctly encrypted handoff to its public key and checked only that the supplied vault ID matched the supplied vault key. Any QR observer could make such a box. `sync-worker/src/index.ts:97-116` accepts the first unauthenticated writer; `Shared/ChromeLink.swift:49-68` produces the legitimate box with the same public QR data. The QR channel is 128 random bits, which blocks guessing, but does not authenticate someone who has seen it.

**Fix and verification:** Chrome now holds the handoff in trusted session storage without linking or unlocking. The phone first requires the 16-character check code shown beside the QR in the Vault Chrome popup, then after the server write shows an eight-digit code derived from the channel and both ephemeral public keys. The user must type that phone code into the Chrome extension popup; one wrong attempt clears the pending handoff (`Shared/ChromeLink.swift:41-83`, `chrome-extension/local.js:38-47,171-238`, `chrome-extension/popup.js:47-88`). `node e2e/security_link_roundtrip_test.mjs` used the actual Debug Swift sender, Chrome JS receiver, and local Worker: the derived codes matched and Chrome unlocked only after code entry. The targeted Swift code-vector test passed. An observer can still consume or preempt the public box to deny pairing, but cannot silently install their own vault. A physical two-device UI test remains necessary.

### 2. Sibling domains could receive another tenant's credentials | High | fixed

**Attacker:** Owner of a sibling host on a multi-tenant service, such as `evil.github.io` beside a victim's `alice.github.io`. A user visit and fill selection were needed. Confidentiality was high because the wrong site's menu could offer the saved login.

**Proof:** `node e2e/security_domain_test.mjs` constructs a synthetic encrypted Chrome vault and requests a fill for `https://evil.github.io` using an item saved for `https://alice.github.io`. Before the fix, the assertion failed because the fill returned `ok: true`. The Swift matching test also failed before the fix. The old `Domain.base` logic collapsed both hosts to `github.io`; the same pattern existed in Chrome. See `Shared/Models.swift:176-192`, `chrome-extension/local.js:207-219`, `Shared/CredentialIdentities.swift:12-55`, and `AutoFill/Shared/AutoFillCore.swift:120-155`.

**Fix and verification:** Commit `267c1bf` restricts matches to the saved host and its descendants, registers exact saved hosts for AutoFill, and checks the direct AutoFill ID against the matched list. The Node PoC and iOS `testDomainMatchingBlocksLookalikes` pass after the fix. A login saved only for `accounts.google.com` no longer automatically covers `mail.google.com`; users can add the intended sibling URL or save at `google.com` if they want subdomain coverage.

### 3. An HTTP page could receive a saved password for the same host | High | fixed

**Attacker:** Network attacker able to change an HTTP page, or an HTTP site operator, when the user visits and selects the offered login. Confidentiality is high; user interaction is needed.

**Proof:** The synthetic Chrome vault in `e2e/security_domain_test.mjs:25-33` requests `fill` for `http://alice.github.io` against a login saved for `https://alice.github.io`. Before this fix, the new assertion failed with `true !== false`. Matching compared hosts without rejecting HTTP. The native Mac fill path used that matching result too.

**Fix and verification:** Commit `2fdd804` rejects non-HTTPS fill URLs in `chrome-extension/local.js:214-219,274-279`, `chrome-extension/background.js:90-96,258-264`, `Mac/BrowserBroker.swift:119-128`, and `Shared/Models.swift:187-192`. The synthetic Chrome test, targeted iOS matching test, Mac Debug build, and JS syntax checks pass. The full Chrome browser runs were unavailable, so no claim is made about the rendered HTTP menu. This commit also makes the test-only sync URL loopback-only and changes Chrome fixtures to local HTTPS, allowing the existing E2E tests to be run without a production sync request.

### 4. Remembered 2FA code could be offered on a sibling tenant's site | Medium | fixed

**Attacker:** Owner of a sibling host if a user had recently selected the victim site's login and then visited the attacker site within the memo lifetime. The displayed one-time code could aid account takeover during its short validity window; the test proved offering, not a remote page reading the iframe.

**Proof:** `node e2e/security_otp_tenant_test.mjs` drives the real background message handler with synthetic Chrome storage. With the domain fix already applied but before this fix, the attacker site had `0` matching logins while `menu-data` still offered the victim login's 2FA code. The old memo used the registrable base domain. See `chrome-extension/background.js:88-89,237-264`.

**Fix and verification:** Commit `d1437c8` uses the exact current host for the memo and checks that the code's login is in the current site's login list before returning it. The PoC now reports `other tenant: 0 logins, 2FA code offered: false`; `menu-code` is denied.

### 5. A second local AI helper could reuse another helper's 15-minute grant | Medium | fixed

**Attacker:** Local process able to launch the signed `vault-mcp` helper and send requests under the same displayed client name, after the owner approved that site for another helper. Local execution and a prior approval are required; the effect is disclosure of one saved login without a new approval card.

**Proof:** `python3 e2e/security_ai_grant_test.py` launches the Debug Mac app and two independent signed helpers against the throwaway test vault. Before the fix, the first helper obtained a window grant, the second helper received the same site's login without a new card, and the first continued to work. The grant key used only the host. See `Mac/AIBroker.swift:12-17,75-117` and `MCP/main.swift:9,48`.

**Fix and verification:** Commit `d6367bb` gives each helper process a random session ID and keys its grants by `(site, session)` while retaining the same per-site user display and revocation. The test-only approval hook allows the first approval and denies the next; after the fix the second helper is denied and the first remains allowed. This protects against independent helpers, not a process that has compromised and can issue requests through the already approved helper itself.

### 6. A leaked sync code exposed a password wrap to offline guessing | Medium | fixed

**Attacker:** Anyone who obtains the 128-bit sync code from the user's screen, notes, or another disclosure, and faces a weak master password. The attacker does not need the bearer token or any online guessing quota. Confidentiality becomes high if the password is guessed; the code leak and weak password are both necessary.

**Proof:** The original local PoC uploaded a synthetic vault with a deliberately weak test master. An unauthenticated GET of `/v/:id/envelope` returned `passwordWrap` and the PBKDF2 salt and iteration count. One offline guess unwrapped the vault key, derived the bearer token, fetched the ciphertext, and read `synthetic-secret`. This was one known candidate, not a measured cracking rate. The new `node e2e/security_envelope_test.mjs` failed before the fix because `passwordWrap` was present. After the fix it observes only the recovery-code wrap and can still open the synthetic vault with its generated recovery code. The older local row left by the pre-fix test also returned HTTP 200 with `passwordWrapPresent: false` after the Worker update. See `sync-worker/src/index.ts:72-81,136-142,159-160`, `Shared/Crypto.swift:21-30,97-119`, and `Shared/Sync.swift:142,161-175`.

**Fix and verification:** The apps and Chrome now upload only the recovery-code wrap; the Worker rejects malformed wraps, removes legacy password wraps from stored rows on access, and returns only the recovery wrap from `/envelope`. Joining a new iPhone or Mac now needs the saved high-entropy recovery code, then creates a new local master-password wrap. Chrome receives its full password envelope inside the ECDH-sealed phone handoff and can later unlock from local storage without asking the server (`Shared/ChromeLink.swift:53-54`, `chrome-extension/local.js:113,127,196-222,294-299`). The native `security_native_join_test.mjs` rejected a wrong recovery code and restored a synthetic vault with the chosen local master password. `security_link_roundtrip_test.mjs` confirmed Chrome's later master-password unlock and the absence of the password wrap from sync. Existing server backups or previously downloaded password wraps cannot be recalled. Changing the master password does not invalidate an already downloaded wrap because it still protects the same vault key; a possibly compromised existing vault needs a new vault key and data migration. A user who has lost the recovery code cannot join a new device by master password alone.

### 7. Chunked unauthenticated uploads bypassed Worker body limits | Medium | fixed

**Attacker:** Remote client that can send chunked requests with no `Content-Length`. This consumed Worker memory and Durable Object work without a vault token for link requests; repeated requests could deny service. The test did not measure Cloudflare billing or a production outage.

**Proof:** `node e2e/security_worker_size_test.mjs` sends an 8 MiB plus one byte vault PUT and a 4 KiB plus one byte link PUT as streams to the local Worker. Before the fix, the vault path ended in a 500 `SQLITE_TOOBIG` and the oversized link returned 200. The old check looked only at the optional header. See `sync-worker/src/index.ts:16-54`.

**Fix and verification:** Commit `f9ec1f4` reads request bodies with actual byte caps before routing to Durable Objects. Both oversized requests now return 413; normal vault and one-time link operations still pass. This bounds one request, not the number of distinct channels an adversary can create.

### 8. A crafted Dashlane ZIP could force excessive allocation or malformed reads | Medium | fixed

**Attacker:** Person who supplies a malicious import file that the user chooses to import. Availability is the main impact; user interaction is required. No vault disclosure was demonstrated.

**Proof:** `Tests/VaultTests.swift:84-95` constructs a small compressed archive whose declared expanded entry exceeds 16 MiB and another with a truncated central-directory name. Before the fix, the oversized-entry rejection test failed because `Zip.inflate` allocated from the untrusted declared size. See `Shared/DashlaneImport.swift:194-253`.

**Fix and verification:** Commit `a321951` caps the archive at 64 MiB, each expanded entry at 16 MiB, total expansion at 64 MiB, and checks central and local offsets before reading or allocating. The two rejection tests and existing valid ZIP inflation test passed in the iOS simulator.

### 9. Passive web-page requests could keep Chrome unlocked indefinitely | Medium | fixed

**Attacker:** Remote web page that can repeatedly focus visible login fields and thereby cause the content script to request login counts. It cannot read the vault through this path, but it can defeat the 30-minute idle lock and leave the vault key in Chrome session storage longer than intended. Confidentiality impact requires a later separate compromise or access to the unlocked browser. The page-level trigger is supported by `chrome-extension/content.js:224-248`; a full browser run was unavailable.

**Proof:** `node e2e/security_idle_lock_test.mjs` drives the real background handler with a synthetic sender URL and encrypted throwaway vault. Before the fix, a `page-logins` request at minute 29 changed `lastUse` from `1700000000000` to `1700001740000`, so the lock timer restarted without user action. The test failed at `a passive page request must not reset the idle timer`. See `chrome-extension/background.js:125-137` and `chrome-extension/local.js:54-63,75-88,241-264`.

**Fix and verification:** Commit `691ac76` refreshes `lastUse` only for deliberate extension actions: fill, save, search, or an explicitly clicked code. Passive page counts, form checks, menu display, and status checks no longer refresh it. The same test now passes: a passive request leaves the time unchanged, an extension search refreshes it, and a later passive request finds the vault locked. The domain and 2FA synthetic regressions also pass. A physical 30-minute Chrome run remains untested.

### 10. Disconnecting from the AI socket could terminate the Mac app | Low | fixed

**Attacker:** Unprivileged local process that can connect to the test app's Unix socket and close before the rejection response. The effect is local denial of service, not vault reading.

**Proof:** `python3 e2e/security_socket_dos_test.py` connects and disconnects repeatedly from the Debug test socket. Before the fix, the app exited with signal `-13` (`SIGPIPE`). See `Mac/AIBroker.swift:270-312`.

**Fix and verification:** Commit `e82b9e2` sets `SO_NOSIGPIPE` on accepted sockets. The same test left the test app alive after ten disconnects. The socket remained scoped to the throwaway `Test` directory.

### 11. A fake Chrome QR could receive the vault key before Chrome confirmation | High | mitigated

**Attacker:** A remote site or person who persuades the owner to scan a QR outside the real Vault Chrome extension popup and approve Face ID. The fake QR contains the attacker's P-256 public key and a fresh handoff channel. Confidentiality impact is high because the key opens the whole vault; scanning and biometric approval are required.

**Proof:** `node e2e/security_link_roundtrip_test.mjs:34-69` generates a second QR from an attacker-controlled key. Against the pre-fix signed Debug sender and local Worker, scanning it returned `LINKED`, and the attacker's private key decrypted the box, derived the sync token, fetched the ciphertext, and read the known synthetic password. Observed: `Pre-fix fake QR decrypted the synthetic vault password`. The eight-digit code that Chrome asked for came after the key had already been sent. See `Shared/ChromeLink.swift:62-83`.

**Fix and verification:** The real extension now shows a separate 64-bit check code displayed as 16 characters beside its QR (`chrome-extension/local.js:43-47,175-181`, `chrome-extension/popup.js:47-68`). The phone requires that code before Face ID or any network key handoff, and `ChromeLink.send` enforces the check (`Shared/SyncViews.swift:275-313`, `Shared/ChromeLink.swift:52-63`). The same test now gives the fake QR the real extension's code and observes an error with no box posted; the genuine QR and code still complete the link. This prevents a substituted QR from silently obtaining the key when the owner reads the code from the genuine extension popup. A convincing fake popup can still trick someone into entering the attacker's own matching code. There is no cryptographic attestation of an arbitrary browser QR, so users must check the code inside the actual Vault extension popup. A physical UI test remains outstanding.

## Checks that held up

- **Cryptography, code and unit tests:** The vault key comes from `SecRandomCopyBytes`; CryptoKit AES-GCM uses fresh nonces and distinct AAD labels for vault, password wrap, recovery wrap, and link boxes (`Shared/Crypto.swift:39-43,74-99`, `Shared/ChromeLink.swift:50-57`). An existing unit test asserts that a tampered synthetic vault does not open; that specific test was not rerun during this audit. Secure Enclave wrapping requires `biometryCurrentSet` (`Shared/Crypto.swift:129-156`). The recovery alphabet actually has 31 symbols, not the comment's 32, but 30 generated symbols still provide about 145 bits of minimum entropy even with modulo bias. This was not a practical break.
- **Sync, local Worker tests:** A wrong bearer token could neither read nor replace a synthetic vault (401); a stale version PUT returned 409. There is no delete endpoint. Token and ID are separately derived from the key. The phone-code and recovery-wrap fixes address the confirmed QR handoff and offline envelope paths. See `sync-worker/src/index.ts` and `Shared/Sync.swift`.
- **Browser and native bridges, code review:** `sender.url` comes from Chrome's message sender, not page message text. Extension iframe messages check their source and extension origin; the menu's credential text is rendered as text nodes. The native helper checks its Google-signed parent and extension origin, and the Mac socket checks its peer's code signature and pairing key (`Browser/main.swift:17-40,94-111`, `Mac/BrowserBroker.swift:76-82`, `Mac/AIBroker.swift:340-351`). These are code-review findings, not a full browser exploit test.
- **Device data, code review:** Keychain generic-password items use the data-protection Keychain and `WhenUnlockedThisDeviceOnly` (`Shared/Crypto.swift:207-237`). iOS blocks third-party keyboards and covers app content when inactive (`iOS/VaultApp.swift:5-8,44-65`). Passkey lookup compares the requested RP ID to stored passkeys (`Shared/VaultStore.swift:165-175`). These claims were not validated on a physical device.
- **Repository:** A `git log --all -p` scan of about 1.8 MB of history patches found no matches for the private-key, Stripe live, AWS, GitHub, or Slack token patterns used. `project.yml:78-125` enables hardened runtime for Mac targets, and source entitlements did not contain `get-task-allow`. This is not a complete secret scan or a Release-signature validation.

## Limits and unproven cases

- Full Chrome UI E2E was not run: `playwright-core` and Chrome for Testing were unavailable. The synthetic tests exercised the extension's actual local/background JS functions, but could not prove page-level clickjacking resistance, iframe isolation in Chrome, 30-minute lock timing, or a rendered menu on HTTP.
- Physical iPhone and Mac device tests were not run. Face ID / Touch ID prompts, screenshot and app-switcher privacy, clipboard expiry, associated-domain AutoFill matching, and passkey signing in third-party apps need physical-device or signed browser tests. Existing passkey unit code was inspected, not used to make an assertion on a live relying party.
- A malicious or compromised sync server may be able to replay an older valid ciphertext to a newly joined device because the client does not authenticate a monotonic version inside the sealed payload (`Shared/Sync.swift:125-159`). This remains **unproven**. Prove it with a controlled Worker that returns an earlier valid blob to a device with a newer local copy, then test deletion resurrection and client warning behavior.
- A page may be able to visually trick a user into clicking a real extension iframe or save bar. This remains **unproven** without a browser test that measures overlays, frame coordinates, and user activation. The QR attack above does not depend on clickjacking.
- Release entitlements, built app signatures, full git object history, and production Cloudflare behavior were not tested. Production sync and the real vault were explicitly out of bounds.

## Five changes with the greatest security value

1. Publish the confirmed fixes, then test QR pairing and recovery-code join on physical devices before distributing app builds.
2. Add vault-key rotation and safe re-encryption for any existing vault whose old password wrap may have been downloaded.
3. Add recovery-code rotation from an unlocked device so loss of the paper code does not prevent adding another device.
4. Test and address ciphertext rollback with a controlled Worker and a trusted version or digest shown by an existing device during join.
5. Commission an independent review of browser UI isolation, native bridge identity checks, and release signatures.

## Reproduction and branch state

Build and run only a Debug throwaway vault. From the repo root:

```sh
xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Debug -destination 'platform=macOS' -derivedDataPath build/security-audit-dd build
(cd sync-worker && npx wrangler dev --local --port 8787)
node e2e/security_domain_test.mjs
node e2e/security_otp_tenant_test.mjs
node e2e/security_idle_lock_test.mjs
node e2e/security_worker_size_test.mjs
node e2e/security_link_hijack_test.mjs
node e2e/security_link_roundtrip_test.mjs
node e2e/security_native_join_test.mjs
node e2e/security_envelope_test.mjs
python3 e2e/security_ai_grant_test.py
python3 e2e/security_socket_dos_test.py
VAULT_TEST_MODE=1 VAULT_TEST_CLEANUP=1 build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault
```

Start the Worker in another terminal before its Worker-backed tests. Do not point these tests at production. The `security-audit` branch has one local commit per fixed finding and separate PoC commits. This report records local tests only; GitHub publication and physical-device checks are separate outcomes.
