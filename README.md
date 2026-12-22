# Vault

**Every password. One combination.**

A free, open-source password manager for iPhone, Mac and Chrome. Logins, passkeys, one-time codes and cards are encrypted on your device with AES-256-GCM, and only your master password or Face ID / Touch ID opens them. No account, no tracking, no subscription.

- **Sealed on your device.** The vault key is wrapped by a Secure Enclave key, by your master password (PBKDF2, 650,000 rounds) and by a one-time recovery code. Nothing readable leaves the device.
- **Fills where you sign in.** AutoFill on iPhone and Mac, a Chrome extension, passkeys and one-time codes.
- **Moves in from other apps:** Dashlane, 1Password, Bitwarden, LastPass, Chrome, Apple Passwords, Google Authenticator, and any app that supports Apple's Credential Exchange.
- **Read every line.** Native SwiftUI apps and a plain Manifest V3 extension with one bundled QR library, MIT licensed.

> **Status:** Vault is used every day by its author, but it has not had an independent security audit yet. Read the [security model](#security-model) and decide for yourself.

## Features

- Logins, passkeys, one-time codes (TOTP), cards, bank accounts, IDs, secure notes, personal info
- AutoFill on iPhone and Mac (passwords, passkeys, one-time codes), exact-site matching against look-alike domains
- Password generator (words or characters) and Password Health (weak, reused, old, breached via k-anonymity)
- Import from Dashlane (CSV, zip or JSON), 1Password (CSV), Bitwarden (CSV or unencrypted JSON), LastPass (CSV), Chrome (CSV) and Apple Passwords (CSV), read in memory; the app that made the file is recognised from its header. Exact duplicates are skipped, a login already in Vault only gains what it lacks, and a password in Vault is never replaced. The review shows new, updated and skipped counts.
- Google Authenticator: scan its Transfer accounts QR code on iPhone (or import a text file of its links on Mac)
- QR scanner to move two-factor accounts from apps without export (for example Authy)
- Trash: deleted items stay 30 days (synced, hidden from lists, AutoFill, Chrome, Health and the AI helper), with Restore, Delete Now and an Undo bar right after deleting
- Custom fields on any item: name them yourself and mark private ones Hidden
- Sort by name, recently used or recently changed; filter by collection; swipe to copy a password, favorite or delete
- Encrypted backup file (.vaultbackup) that opens only with your master password or recovery code, restore from it, and an unencrypted export (CSV or JSON) behind a warning and Face ID, Touch ID or the master password
- Forgot your master password: unlock with the recovery code, then Vault requires a new master password and gives you a new recovery code before it opens
- End-to-end encrypted sync through a small Cloudflare Worker that only stores ciphertext
- Favorites, auto-lock, lockout after repeated wrong master passwords, third-party keyboards blocked on iPhone
- Create a login straight from AutoFill during sign-up: app name, one-tap usernames from your own list, generated password (iOS 26.2 save and generate requests supported)
- Chrome extension: fill from a menu under the login box, save new logins, update changed passwords, generate passwords that fill both boxes, two-step sign-ins, 2FA codes
- Link a Mac, Chrome or Firefox to your iPhone by scanning one QR code and checking that both screens show the same 6-digit number (nothing to type); the browser then keeps its own end-to-end encrypted copy, or it can use the Mac app instead
- Firefox add-on built from the same extension code (`scripts/build-firefox.mjs`)
- Safari web extension inside the Mac app, using the same extension code and talking to the Mac app over a local socket. Tested: the link between the Mac app and the extension. Not yet tested: filling and saving in real Safari (Safari automation was not set up).
- Encrypted file attachments (photos and documents), sealed on the device in chunks before upload
- Light and dark themes, tags, iPad layout
- English and Spanish (iPhone, iPad, Mac, AutoFill and the browser extensions). The Spanish was written with AI help and checked in the app, but has not been reviewed by a native speaker yet.
- Your own sync server: point the apps at it in Settings, with an optional sign-up code so only your devices can create vaults (see SETUP.md)
- Optional AI assistant access on Mac through a local MCP helper, off until you turn it on: Vault fills one login into Chrome per request (the AI never sees the password), Touch ID each time, audit log, no list or export. Reading a password as text is a second switch, also off by default.
- Mac: a Password Generator window (Option-Command-G) that works while Vault is locked, and Erase Vault from This Mac after Touch ID or the master password

## Security model

| Threat | Protection |
| --- | --- |
| Stolen locked device | Vault and key envelope live in the data protection Keychain, this device only. The Secure Enclave key needs your current biometrics. |
| Guessing the master password | PBKDF2-SHA256 with 650,000 rounds plus a lockout (30 s up to 15 min after 5 wrong tries). |
| Compromised sync server | Server stores the sealed vault and a recovery-code key wrap, never the master-password wrap. The generated recovery code has about 148 bits of entropy (30 symbols, 31-symbol alphabet, no modulo bias). Vault ID and server token are derived from the vault key. |
| Phishing | AutoFill offers logins only for the saved host and its subdomains. |
| Chrome extension (linked to iPhone) | The phone requires the check code shown beside the QR in the Vault Chrome popup before sending key material. The vault key and master-password wrap then arrive sealed to a one-time browser key (ECDH P-256, HKDF, AES-GCM) through a write-once, read-once server channel. Chrome also requires the code shown on the phone before accepting the handoff. The vault key stays in Chrome's in-memory session storage and is dropped after 30 idle minutes, on Mac lock, or when Chrome quits. The encrypted password wrap stays in Chrome's local storage for later master-password unlock. Logins for other sites need the master password. The login list is drawn in an extension frame the page cannot read. |
| Chrome extension (through the Mac app) | Native messaging helper signed by the same team checks that Google Chrome started it; each browser is paired once with a matching code and Touch ID; other-site fills need Touch ID. |
| Rogue local process asking the AI bridge | Unix socket (0600) accepts only the helper signed by the same team, verified by code signature. Every request needs a click plus Touch ID. |

Not covered: an attacker with your unlocked device and your biometrics, or malware with full control of your Mac.

To add a Mac, choose Link this Mac on it and scan its QR code with Vault on the iPhone (Settings, Link a Mac or Browser). The Mac shows a check code you type on the iPhone; the iPhone then shows an 8-digit code you type on the Mac, which takes nothing until it matches. The vault key travels sealed to the Mac's one-time key, through the same one-time hand-off channel Chrome uses. To join by typing instead, enter its sync code, the recovery code saved during setup, and a master password for the new device. Keep the recovery code offline. The sync server cannot recover a lost code, and it never provides a master-password wrap to a new device.

## Build

Step-by-step setup, from clone to iPhone, Mac and Chrome with your own sync server: [SETUP.md](SETUP.md). It also has a copy-paste prompt so your AI coding assistant can do the setup with you. Short version:

Requirements: Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. `cp local.example.yml local.yml` and set your team ID and, if you want sync, your sync URL.
2. `xcodegen generate`
3. Open `Vault.xcodeproj` and run the `Vault` (iOS) or `VaultMac` scheme.

Tests: `scripts/test-all.sh` runs everything on your Mac in test mode (worker type check, a local sync worker, iOS unit tests, the Debug Mac app, every end-to-end script). It never touches your real vault. See [e2e/README.md](e2e/README.md) for single tests. GitHub Actions runs the worker check, the Node end-to-end tests, the iOS unit tests and an unsigned Mac build on every push (`.github/workflows/ci.yml`); tests that need your signed Mac app run only locally.

Mac release: `scripts/release-mac.sh` archives with the Developer ID signing in `local.yml`, checks the signature and zips it. Add `--notarize <keychain profile>` to notarize, staple and check Gatekeeper. See [CHANGELOG.md](CHANGELOG.md) for what changed.

Bundle IDs use `com.damediaco.*`. Change them in `project.yml`, the entitlements, and `Shared/Crypto.swift` (Keychain service and access group) for your own builds.

### Sync server (optional)

`sync-worker/` is a Cloudflare Worker with a SQLite Durable Object. Copy `wrangler.jsonc` to `wrangler.local.jsonc`, set `account_id` and your route, then `npx wrangler deploy -c wrangler.local.jsonc`.

Limits built into the worker (no paid Cloudflare products needed):

- Per vault: 120 requests a minute for its own devices (valid server password), and a separate 20 a minute for everything else (envelope reads for joining, wrong passwords), so nobody can use up a vault's own budget.
- Per client IP (`cf-connecting-ip`): 30 new vaults an hour and 100 a day, 60 new browser-link channels an hour.
- Body size: 6 MiB for a vault (apps show "Vault too large to sync"), 4 KB for a link hand-off.
- Link channels are deleted by a Durable Object alarm 10 minutes after they are written; IP counters a day after last use.
- Vaults are never deleted for inactivity. An automatic delete would leave a device that comes back later with a rollback error, so it is left out on purpose.

### Chrome extension

See [chrome-extension/README.md](chrome-extension/README.md). Set your sync server URL in `chrome-extension/local.js` (`SYNC`) and in `host_permissions` in `chrome-extension/manifest.json`, then load the folder unpacked in `chrome://extensions`. For the Mac app bridge, also put your own extension ID in `Browser/main.swift` and `Mac/BrowserBroker.swift` (or keep the `key` in the manifest).

### AI assistant (optional, Mac)

The Mac app ships `vault-mcp` in `Vault.app/Contents/MacOS/`. Register it with Claude Code:

```
claude mcp add -s user vault -- /Applications/Vault.app/Contents/MacOS/vault-mcp
```

It is off until you turn on "Allow Claude to fill logins" in Vault's Claude access settings on the Mac
(new installs start with it off).
The `fill_login` tool has Vault fill the login into the open Chrome tab, only when that tab is the
login's own https site; Claude hears only whether it worked. A "few minutes" approval covers one site
and one Claude session for at most 5 minutes. `get_login` returns the password as text and works only
if you also turn on "Let AI read passwords as text"; it asks for Touch ID every time, with no time window.
Both share the hourly limit (10), the request log and each login's "Claude may use this login" switch.
The on or off choice syncs to your other devices (the iPhone hides the per-login switch while it is off).
Turning it off anywhere turns it off on every Mac; turning it on only applies to the Mac where you do it.

## Not built yet

- No Android, Windows or Linux app.
- No sharing with other people and no emergency access. A design for shared vaults is in SHARING_DESIGN.md; none of it is built.
- Field-level merge (keeping two people's edits to different parts of one login) is written and unit-tested but switched off; see SYNC_MERGE_DESIGN.md.
- Counter-based (HOTP) one-time codes are not supported; they are skipped on import.
- Passkeys cannot come in from export files (the files do not carry them); the import review lists those sites.
- The release script notarizes the Mac app once you add a notarytool profile.
- No independent security audit.

## License

MIT, see [LICENSE](LICENSE). Third-party material is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
