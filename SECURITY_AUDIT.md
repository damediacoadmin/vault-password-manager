# Vault security audit

28 November 2026. Local `security-audit` branch. No production sync request, real Vault Keychain access, installed app data access, or production Worker deployment was part of this audit. All runtime vaults and passwords below were synthetic. Worker tests used `http://127.0.0.1:8787` with `npx wrangler dev --local --port 8787`. Native tests used Debug builds and `VAULT_TEST_MODE=1` where a vault was opened. Earlier fixes were published to GitHub; the rotation and rollback follow-up below was tested locally before source publication.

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

**Fix and verification:** The apps and Chrome now upload only the recovery-code wrap; the Worker rejects malformed wraps, removes legacy password wraps from stored rows on access, and returns only the recovery wrap from `/envelope`. Joining a new iPhone or Mac now needs the saved high-entropy recovery code, then creates a new local master-password wrap. Chrome receives its full password envelope inside the ECDH-sealed phone handoff and can later unlock from local storage without asking the server (`Shared/ChromeLink.swift:53-54`, `chrome-extension/local.js:113,127,196-222,294-299`). The native `security_native_join_test.mjs` rejected a wrong recovery code and restored a synthetic vault with the chosen local master password. `security_link_roundtrip_test.mjs` confirmed Chrome's later master-password unlock and the absence of the password wrap from sync. Existing server backups or previously downloaded password wraps cannot be recalled. Changing the master password does not invalidate an already downloaded wrap because it still protects the same vault key; the vault-key rotation in finding 13 addresses future copies. A user who has lost the recovery code cannot join a new device by master password alone.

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

**Fix and verification:** The real extension now shows a separate 64-bit check code displayed as 16 characters beside its QR (`chrome-extension/local.js:43-47,175-181`, `chrome-extension/popup.js:47-68`). The phone requires that code before Face ID or any network key handoff, and `ChromeLink.send` enforces the check (`Shared/SyncViews.swift:311-380`, `Shared/ChromeLink.swift:52-63`). The same test now gives the fake QR the real extension's code and observes an error with no box posted; the genuine QR and code still complete the link. This prevents a substituted QR from silently obtaining the key when the owner reads the code from the genuine extension popup. A convincing fake popup can still trick someone into entering the attacker's own matching code. There is no cryptographic attestation of an arbitrary browser QR, so users must check the code inside the actual Vault extension popup. A physical UI test remains outstanding.

### 12. A sync server could replay an older valid vault | Medium | fixed for existing devices, confirmed on a new device

**Attacker:** A compromised or malicious sync server that controls responses for one vault. It cannot forge ciphertext without the vault key, but it can keep an old valid ciphertext and return it later. Integrity and availability impact are high because recent additions or deletions can disappear from the displayed vault; server control is a strong prerequisite. TLS prevents an ordinary network observer from substituting the response.

**Proof:** Start the local Worker and run `node e2e/security_rollback_test.mjs`. The script seeds a Debug throwaway vault at version 1, advances it to version 2, then uses a loopback proxy to return the old ciphertext. Before the fix, the native client printed `SYNC Up to date` and wrote another version after accepting the replay. After the fix it prints `SYNC Rollback detected`, and the Worker version stays unchanged. A second response paired the old ciphertext with a forged higher outer version; the client also rejected it. `node e2e/security_chrome_rollback_test.mjs` makes the actual Chrome sync code reject both responses and keep its current synthetic login. The test then erased the throwaway local vault and joined as a fresh device through the proxy: it accepted the old version because it had no trusted checkpoint. This residual was observed, not inferred.

**Fix and verification:** Each new sealed payload now authenticates its server revision inside AES-GCM (`Shared/Models.swift:147`, `Shared/Sync.swift:134-141`, `chrome-extension/local.js:127-136`). Existing devices pin the last accepted version and ciphertext hash in the data-protection Keychain or trusted Chrome local storage, reject lower versions and same-version substitutions, and do not write on rejection (`Shared/Crypto.swift:296-314`, `Shared/Sync.swift:302-345`). A pinned legacy blob may be read again only if it is byte-for-byte unchanged. The native, Chrome, and Mac Debug tests passed. A new device still needs a checkpoint obtained from an existing trusted device, or it cannot distinguish an old valid copy from the latest one. Since build 11 a Mac or Chrome linked by QR code gets that checkpoint from the iPhone. Recovery with only a paper code remains vulnerable to server replay.

### 13. A leaked old recovery code or key wrap could remain useful indefinitely | High | fixed for future server copies

**Attacker:** A person who obtained a recovery code or the vault key through an old wrap, or a thief with an old device copy. Such a person can derive the old sync ID and token and read or replace the old ciphertext. Full vault confidentiality and integrity are at stake, but the attacker first needs a code, key, or successful password guess. Changing only the master password did not change the vault key.

**Proof:** The prior envelope PoC showed that an exposed key wrap could lead to the same vault key used by sync. Before this change there was no rotation operation and no authenticated way to retire an old sync ID. With the local Worker, `node e2e/security_rotation_test.mjs` now proves a new random key and code produce a different sync ID, the old recovery code fails to join the new ID, the old `/envelope` and vault endpoints return 410, and an old-device PUT cannot recreate the retired identity. It also proves a wrong master password cannot rotate, a failed DELETE leaves the old local vault intact, and a concurrent old-device PUT produces a 409 conflict rather than deleting that newer copy. A forced Debug crash after old-server retirement left the old local vault unlockable and allowed a retry. The synthetic logins survived normal rotation and a new-device join.

**Fix and verification:** Settings now offers one combined vault-key and recovery-code rotation, requiring the current master password (`Shared/SyncViews.swift:105-193`, `Shared/VaultStore.swift:106-111`, `Shared/Sync.swift:183-289`). It uploads the new sealed vault, conditionally retires the old server version, then switches the envelope, ciphertext, and sync checkpoint with one Keychain pointer (`Shared/Crypto.swift:240-315`, `Shared/VaultStore.swift:220-229`). The Worker keeps a permanent tombstone; retirement requires the old bearer token and exact version (`sync-worker/src/index.ts:136-166`). Chrome locks and requires relinking when it sees HTTP 410 (`chrome-extension/local.js:111-116`). Mac and iOS simulator Debug builds, the local Worker rotation PoC, native join, and Chrome regression passed. Old offline device copies, already downloaded ciphertext, and server backups cannot be recalled. Users should change passwords that may already have been exposed.

## Checks that held up

- **Cryptography, code and unit tests:** The vault key comes from `SecRandomCopyBytes`; CryptoKit AES-GCM uses fresh nonces and distinct AAD labels for vault, password wrap, recovery wrap, and link boxes (`Shared/Crypto.swift:39-43,74-99`, `Shared/ChromeLink.swift:50-57`). An existing unit test asserts that a tampered synthetic vault does not open; that specific test was not rerun during this audit. Secure Enclave wrapping requires `biometryCurrentSet` (`Shared/Crypto.swift:129-156`). The recovery alphabet actually has 31 symbols, not the comment's 32, but 30 generated symbols still provide about 145 bits of minimum entropy even with modulo bias. This was not a practical break.
- **Sync, local Worker tests:** A wrong bearer token could neither read nor replace a synthetic vault (401); stale PUT and conditional DELETE requests returned 409. The new DELETE requires the correct token and exact version, and a retired ID cannot be recreated (410). Token and ID are separately derived from the key. See `sync-worker/src/index.ts` and `Shared/Sync.swift`.
- **Browser and native bridges, code review:** `sender.url` comes from Chrome's message sender, not page message text. Extension iframe messages check their source and extension origin; the menu's credential text is rendered as text nodes. The native helper checks its Google-signed parent and extension origin, and the Mac socket checks its peer's code signature and pairing key (`Browser/main.swift:17-40,94-111`, `Mac/BrowserBroker.swift:76-82`, `Mac/AIBroker.swift:340-351`). These are code-review findings, not a full browser exploit test.
- **Device data, code review:** Keychain generic-password items use the data-protection Keychain and `WhenUnlockedThisDeviceOnly` (`Shared/Crypto.swift:207-237`). iOS blocks third-party keyboards and covers app content when inactive (`iOS/VaultApp.swift:5-8,44-65`). Passkey lookup compares the requested RP ID to stored passkeys (`Shared/VaultStore.swift:165-175`). These claims were not validated on a physical device.
- **Repository:** A `git log --all -p` scan of about 1.8 MB of history patches found no matches for the private-key, Stripe live, AWS, GitHub, or Slack token patterns used. `project.yml:78-125` enables hardened runtime for Mac targets, and source entitlements did not contain `get-task-allow`. This is not a complete secret scan or a Release-signature validation.

## Limits and unproven cases

- Full Chrome UI E2E was not run: `playwright-core` and Chrome for Testing were unavailable. The synthetic tests exercised the extension's actual local/background JS functions, but could not prove page-level clickjacking resistance, iframe isolation in Chrome, 30-minute lock timing, or a rendered menu on HTTP.
- Physical iPhone and Mac device tests were not run. Face ID / Touch ID prompts, screenshot and app-switcher privacy, clipboard expiry, associated-domain AutoFill matching, and passkey signing in third-party apps need physical-device or signed browser tests. Existing passkey unit code was inspected, not used to make an assertion on a live relying party.
- A newly joined device with only a paper recovery code accepted an older valid ciphertext from the local proxy. This is **proven** in finding 12. The revision is authenticated inside the ciphertext, but a first-time device has no trusted latest revision. A future join flow can transfer a checkpoint from an existing device; a recovery-only flow must warn that freshness cannot be verified.
- Key rotation cannot erase already downloaded vault copies or prevent an offline old device from opening its own cached data. The permanent server tombstone and Keychain slot switch were exercised in local Debug tests, not against Cloudflare production or a physical device. A crash can leave an orphaned new ciphertext on the server if it occurs after upload but before the old server copy is retired; the key and recovery code for that orphan are not shown, and the old local vault remains available for retry.
- A page may be able to visually trick a user into clicking a real extension iframe or save bar. This remains **unproven** without a browser test that measures overlays, frame coordinates, and user activation. The QR attack above does not depend on clickjacking.
- Release entitlements, built app signatures, full git object history, and production Cloudflare behavior were not tested. Production sync and the real vault were explicitly out of bounds.

## Five changes with the greatest security value

1. Give new devices a trusted vault revision and ciphertext fingerprint from an existing device during join, so they can reject a server replay on first use.
2. Test key rotation, recovery join, QR pairing, AutoFill, and Chrome relinking on physical devices before distributing app builds.
3. Provide a clear recovery path when the owner has no existing device, with an explicit warning that a paper code alone cannot verify server freshness.
4. Commission an independent review of browser UI isolation, native bridge identity checks, and release signatures.
5. Test disaster recovery and export with a throwaway vault, including offline copies and a lost recovery code, then document when stored passwords must be changed.

## Follow-up, December 2026

A second review (16 December 2026) led to the changes on the `audit-fixes` branch. As before, every
check used synthetic test vaults, Debug builds with `VAULT_TEST_MODE=1`, the iOS 27.0 simulator and a
local worker on `127.0.0.1:8787`. Nothing was deployed, installed or uploaded.

- **Backup and export.** Settings has an encrypted backup file (`.vaultbackup`): the master-password
  and recovery-code wraps plus the sealed vault, never the device's Face ID or Touch ID wrap. It opens
  only with that vault's master password or recovery code. Restore checks the format and version.
  The unencrypted export (logins as CSV, or everything as JSON) shows a warning and needs Face ID,
  Touch ID or the master password first. The CSV leaves out items in the Trash; the JSON keeps each
  item's Trash date.
- **Recovery reset.** Unlocking with the recovery code no longer opens the vault straight away. Vault
  requires a new master password and shows a new recovery code first, on iPhone and Mac, so a leaked
  code is retired as soon as it is used.
- **AI access off by default, fill mode.** New installs start with Claude access off. The default
  `fill_login` tool has Vault fill the open Chrome tab, only on that login's own https site, and Claude
  hears only whether it worked. Reading a password as text (`get_login`) is a second switch, off by
  default, with Touch ID every time and no time window. Both share an hourly cap of 10 and the log.
- **Chrome lockout.** In iPhone mode, five wrong master passwords are free, then Chrome waits 30
  seconds, 1, 5 and 15 minutes. After 10 wrong tries in a row master-password unlock turns off until
  the QR code is scanned again. A master password change on another device does the same, so an old
  password never unlocks Chrome. The counter is kept on disk, so closing Chrome does not reset it.
- **Trash.** Deleting moves an item to the Trash for 30 days. The flag and date sync. Trashed items
  are hidden from lists, AutoFill, Chrome, Health and the AI helper, and are removed for good (a
  deletion marker) after 30 days on every device, Chrome included.
- **Sync server limits.** Per vault, 120 requests a minute for its own devices and a separate 20 a
  minute for everything else; per client IP, 30 new vaults an hour and 100 a day and 60 new link
  channels an hour; 6 MiB per vault and 4 KB per link hand-off. These are in the code but were not
  deployed as part of this work.
- **Imports.** New readers for 1Password, Bitwarden, LastPass, Chrome, Apple Passwords and Google
  Authenticator transfer links (a small bounds-checked protobuf reader, tested against bad input).
  An import never replaces a password already in Vault.

### Linking a Mac by scanning only (build 10, 17 December 2026)

The Mac link used to ask the user to type a 16-character check code on the iPhone and then an 8-digit
code on the Mac, and to choose a separate master password on the Mac. The owner asked for a link that
needs no typing at all. Build 10 replaces both typed codes with a 6-digit number that both screens
show and the user compares (`Shared/DeviceLink.swift`, `Mac/MacLink.swift`, `Shared/SyncViews.swift`).

**How it works.** The Mac shows a QR code with a random channel, a fresh P-256 public key and its name.
The iPhone scans it, makes its own key pair and a 32-byte random nonce, and posts a hello sealed to the
Mac's key (ECDH, HKDF-SHA256, AES-GCM). The hello carries only a commitment (a hash) of the iPhone's
nonce. The Mac answers with its own random nonce, sealed the same way; only then does the iPhone
reveal its nonce, which the Mac checks against the commitment. Both compute the match number from the
channel, both public keys and both nonces. The iPhone shows "Check that your Mac shows the same
number" and one button, They Match, Link with Face ID. After Face ID it seals the vault ID, the vault
key and its key envelope (master-password wrap and recovery-code wrap, never its Face ID wrap) to the
Mac. The Mac shows the same number with They Match and Cancel. It does not even read the sealed vault
from the server until They Match is clicked, accepts it only from the iPhone key it showed the number
for, checks its shape, then downloads the synced vault, adds Touch ID, and turns sync on. The Mac
unlocks with the same master password and the same recovery code as the iPhone. Every message uses
the existing one-time link channels (read once, gone after 10 minutes, 4 KB each); no server change
was needed. The vault message is 722 bytes.

**Why confidentiality holds.** The vault key is sealed to the private key behind the QR code the
user scanned from their own Mac screen, so only that Mac can open it; the server and anyone watching
the channels see public keys and ciphertext. Nothing secret is sent before Face ID on the iPhone. Each
QR code works for one attempt and for 9 minutes.

**What the comparison protects against, and what it does not.** The danger case is a QR code that is
not the Mac's own (a swapped screen or a photo of another screen) relayed by someone in the middle.
Then the iPhone talks to the attacker, and the attacker, posing as an iPhone, talks to the real Mac.
The two screens show numbers from two different sessions. Because each side commits to its contribution before it sees the other's, the
attacker cannot steer the two numbers to agree: one guess in a million per attempt, and each attempt
needs a fresh QR code and a fresh scan. The protection is only as good as the user's look at the two
numbers. Someone who taps They Match without comparing loses that protection, as with Bluetooth
pairing. Compared with the old typed codes: the old 64-bit check code also stopped a swapped QR
without depending on attention to a comparison, so the new flow trades a stronger but typed check for
a weaker check that is a glance (6 digits, about 20 bits, against an attacker who gets one try). This
was the owner's explicit choice. A racer who reads the QR and says hello first gets no farther than a
number on the Mac that the iPhone never shows; the real iPhone gets no answer (L2) and sends nothing.
Someone who posts a package on the channel from another key is refused and ends the attempt.
What no number check can stop: a fake window or web page that shows its own QR code and then its
own number. The iPhone and the fake show the same number, and the vault goes to whoever runs the
fake. The old typed check code had the same gap (the fake showed its own check code). The defense
is to start linking only from the Vault app on the Mac or the Vault button in Chrome's toolbar, and to
compare with the number on that screen.

**Same master password on the Mac.** The Mac now stores the iPhone's own password wrap. Anyone who
later gets that Mac's Keychain copy can guess the master password offline at the same cost
(PBKDF2-SHA256, 650,000 rounds) as from the iPhone's copy; there is no new exposure beyond having one
more device hold it. A master password change on one device reaches the others as before.

**Chrome (extension 1.4.0, 19 December 2026).** The Vault popup now uses the same handshake
(`vault-chrome2:` QR, `chrome-extension/local.js` link2 functions): the iPhone scans, both show the
same number, the user taps They Match with Face ID on the iPhone and clicks They Match in the popup.
Chrome fetches the vault only after that click, only from the iPhone key it showed the number for,
and checks the vault ID against the key. The link commands are accepted only from the extension's
own pages, never from a web page. The typed check code and 8-digit code are kept under Other ways to
link. Fake-popup risk after this change: unchanged from finding 11. A web page cannot draw inside the
real popup, but it can draw a convincing imitation with its own QR code and its own matching number;
someone who scans that and taps They Match gives the vault key to the page's owner. The typed check
code had the same gap, because the imitation showed its own check code. The real popup opens only
from the toolbar button; a QR code that appears inside a web page is never Vault's.

**Old copies on a new device (finding 12).** The iPhone now sends its newest-version marker (vault
ID, version and ciphertext hash it last accepted) inside the sealed package. A new Mac refuses a
server copy older than that marker, or the same version with a different ciphertext, before saving
anything; Chrome starts its version pin at the marker. Recovery with only the paper code still has no
trusted marker, as before.

**Tests.** `Tests/DeviceLinkTests.swift` (17 tests, including the Chrome code and the marker): the scan-only happy path ends with the same
items, the iPhone's master password and recovery code on the "Mac"; the Mac takes nothing before
They Match and nothing after Cancel; a swapped QR gives different numbers; a racer leaves the iPhone
with no number; a package from another key is refused; an eavesdropper cannot open the hello; expired
and used QR codes are refused; the match number changes with every input; the package fits the 4 KB
limit. `e2e/security_mac_link_test.mjs` (17 checks) runs the same cases between two test app
processes and opens the hello with an independent WebCrypto thief. `e2e/ui_link_flow_test.mjs` drives
the real iPhone screens in the iOS 27.0 simulator with an injected scan and the simulator's Face ID,
compares the number the iPhone shows with the test Mac's, clicks They Match for the Mac only when
they agree, and checks that the Mac saved the vault and lists its logins.
`e2e/security_chrome_scan_link_test.mjs` (19 checks) runs the real Chrome code against the Swift
sender: same number on both sides (and the same number as the Swift test vector), nothing saved in
Chrome before They Match or after Cancel, Chrome unlocks with the iPhone's master password and lists
logins, no Face ID wrap reaches Chrome, an eavesdropper cannot open the hello, a racer leaves the
iPhone with no number, a package from another key is refused, and an expired code is refused.

### Joining with only the recovery code (December 2026)

A brand new device that has only the paper recovery code has no trusted record of the newest
version, so a sync server could hand it an older copy (finding 12). There is no sound way to fix this
with cryptography alone: anything the server once stored, it can store again, including a signed or
sealed "newest version" marker, and the new device has nothing to compare it with. Only an existing
device or the owner knows what is newest.

What the app does now (`Sync.prepareJoin` and `Sync.finishJoin`, `JoinVaultView`): the join stops
after opening the copy and before saving anything, and shows when it last changed, on which device,
and how many items it holds. These come from inside the sealed copy (item, deletion and device dates),
so the server cannot change them; it can only hand over an older copy, which then shows an older date.
The screen says plainly that Vault cannot check this by itself and that, if the owner changed
passwords after that date, they should cancel and link from a device they already use (the QR link
carries the iPhone's newest-version marker and is checked automatically). After a confirmed join the
device pins that version like any other device, so it refuses anything older from then on.

Tests: `DeviceLinkTests.testRecoveryJoinPreviewsBeforeSaving` (nothing is saved before the person
confirms; the shown date is the newest change; the confirmed step saves that copy and unlocks) and
`testLastChangeIsTheNewestDateInsideTheCopy`. Remaining limit: an owner who does not remember when
they last changed anything can still be shown an old copy and accept it.

### Photos and files (December 2026)

Files kept with an item are sealed on the device before they leave it: each file gets its own random
256-bit key, is cut into chunks of up to 1 MB, and each chunk is sealed with AES-256-GCM, bound to the
file's ID, its position and the chunk count, so chunks cannot be swapped, reordered or cut short
without failing. The file's key, name, type, size and SHA-256 live only inside the sealed vault. The
server stores the sealed chunks under random IDs; it learns how many chunks a vault has and their
sizes, nothing else.

On the server (`sync-worker`): chunks need the vault's own token to read, write, list or delete; each
is written once and never replaced; one chunk is at most 1.5 MiB of text; a vault holds at most
250 MiB; retiring a vault deletes its chunks. The apps allow 10 MB a file, 20 files an item and
180 MB a vault. Chunks go up before the vault that refers to them. Removed files stay 30 days (like
the Trash) so other devices catch up, then go; once a day a device deletes server chunks that no item
has referred to for a day. Backups carry the sealed chunks, and restoring queues them for upload.
Erase removes them from the device. Opened files are written to a private temporary folder and
removed when the preview closes or the vault locks.

Tests: `AttachmentTests` (sealing, tamper, limits, names, removal and expiry, older vaults, backup
and restore, upload, download on a second device, clean-up on the server) and
`e2e/security_worker_files_test.mjs`. Known limit: a device still on build 11 or older does not know
about files, and editing an item there drops that item's files.

### Smaller changes in the same round (December 2026)

- **Clickjacking.** The login list and the save bar that Vault draws on web pages ignore clicks and
  Enter until they have been on screen, uncovered and fully opaque for half a second (Chrome's
  IntersectionObserver v2 reports that; Firefox and Safari do not, so there only the half second since
  the frame came into view applies). Tested: a click the instant the list appears, and a click on a
  list the page made see-through, both do nothing.
- **Website icons** are off unless turned on. When on, each site is asked directly for its own icon
  (no third-party icon service), on a cookie-less, cache-less connection, at most 300 KB, https only,
  never for IP addresses or local names, and icons are kept in memory only.
- **Own sync server.** Any https address can be set while sync is off; it never weakens the
  encryption, because the server only ever stores sealed data. Not usable with the browser add-ons,
  which keep their built-in server.
- **Unused vaults** are deleted by the sync server after 400 days with no device reading or writing
  them (with their files). A returning device uploads its copy again. Tested with a short time.
- **Master passwords** need 12 characters and an estimated 50 bits; "password1234" or a keyboard row
  is refused.
- **Password checks** before export, rotation and erase now run off the main thread, with the same
  wrong-try limits.
- **Erase** also removes the custom server choice, lock-after choice, website icons and opened file
  copies.
- **Field-level merge** for sync is designed and built but not switched on; see
  `SYNC_MERGE_DESIGN.md`.

### Not built

No Android, Windows or Linux app; no Safari extension; no sign-up token for self-hosted servers; no
sharing or emergency access; no
counter-based (HOTP) codes; no passkeys from export files. The Firefox add-on is built from the Chrome
code but not yet signed by Mozilla. The Mac app is notarized (build 11). Physical-device checks of
AutoFill and recovery are still to do; QR linking was confirmed on the owner's iPhone and Mac.

**Vault has still not had an independent security audit.** These reviews were done with an AI
assistant on synthetic data. Treat them as a careful self-review, not as an audit.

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
node e2e/security_rollback_test.mjs
node e2e/security_chrome_rollback_test.mjs
node e2e/security_rotation_test.mjs
python3 e2e/security_ai_grant_test.py
python3 e2e/security_socket_dos_test.py
VAULT_TEST_MODE=1 VAULT_TEST_CLEANUP=1 build/security-audit-dd/Build/Products/Debug/Vault.app/Contents/MacOS/Vault
```

`scripts/test-all.sh` runs all of these, the newer ones and the iOS unit tests in one go, with its own local Worker. Start the Worker in another terminal before its Worker-backed tests when running them one by one. Do not point these tests at production. The report records local tests only; GitHub publication and physical-device checks are separate outcomes.
