# Setting up Vault from scratch

This guide takes you from a fresh clone to Vault running on your iPhone, your Mac and Chrome,
with your own private sync server. Plan on about an hour the first time.

## Let your AI assistant do it

Using a coding assistant that can run commands on your Mac (Claude Code, Codex, Cursor and similar)?
Paste this prompt and it will walk through every step below with you:

```
Set up Vault, the open source password manager at
https://github.com/damediacoadmin/vault-password-manager, for me on this Mac.
Follow SETUP.md in that repo step by step.

1. Check my Mac first: Xcode 26 or later, Homebrew, xcodegen, node. Install what is missing with
   Homebrew, and tell me before you install anything.
2. Clone the repo and replace the com.damediaco bundle prefix with com.<my name>
   (ask me what to use).
3. Ask me for my Apple Developer team ID and the domain on my Cloudflare account to use for sync.
   Deploy sync-worker with wrangler (I will log in to Cloudflare in the browser when asked).
   Check that https://<domain>/vault-sync/link/00000000000000000000000000000000 answers 404.
4. Create local.yml from local.example.yml, run xcodegen, and build the VaultMac scheme.
   Install it in /Applications. Then build the Vault scheme for my iPhone (ask me to connect it).
5. Set the sync URL in chrome-extension/local.js and chrome-extension/manifest.json, then tell me
   exactly how to load the extension in chrome://extensions and link it with my iPhone.
6. Finish with the steps only I can do: create the vault and write down the recovery code,
   turn on AutoFill on iPhone and Mac, and import from Dashlane.

Rules: never ask me for my master password, recovery code or any saved password, and never
print them. Do not paste my passwords into chat or logs. Stop and ask before anything that
costs money.
```

## What you need

- A Mac with Xcode 26 or later
- A paid Apple Developer Program membership (AutoFill password providers need it)
- [Homebrew](https://brew.sh), then `brew install xcodegen node`
- A Cloudflare account with a domain on it (for sync; the free plan is enough)
- Google Chrome (for the extension)

## 1. Get the code

```
git clone https://github.com/damediacoadmin/vault-password-manager.git
cd vault-password-manager
```

## 2. Use your own app IDs

Bundle IDs start with `com.damediaco`. Replace that with your own prefix everywhere:

```
grep -rl "com.damediaco" --exclude-dir=.git . | xargs sed -i '' 's/com\.damediaco/com.yourname/g'
```

## 3. Deploy your sync server

```
cd sync-worker
cp wrangler.jsonc wrangler.local.jsonc
```

In `wrangler.local.jsonc`, add `"account_id": "<your Cloudflare account ID>"` and change both
`your-domain.example` values to your domain. Then:

```
npx wrangler login
npx wrangler deploy -c wrangler.local.jsonc
cd ..
```

Your sync URL is now `https://<your domain>/vault-sync/`. The server only ever stores encrypted data.

**Optional: a sign-up code.** Anyone who knows your server's address can store an (encrypted)
vault on it. To allow only your own devices to create vaults, set a code:

```
cd sync-worker
npx wrangler secret put SIGNUP_CODE -c wrangler.local.jsonc
cd ..
```

Then on each device, while sync is off, enter the same code under Settings, Sync Server, Sign-up
code. Vaults that already exist keep syncing without it; the code is needed only to create a new
vault (first sync, or after changing the vault key). Delete the secret to turn it off again.

## 4. Point the apps at it

```
cp local.example.yml local.yml
```

In `local.yml`, set `DEVELOPMENT_TEAM` to your Apple team ID (Xcode, Settings, Accounts) and
`VAULT_SYNC_URL` to `https://<your domain>/vault-sync/v/` (note the `/v/` at the end).

## 5. Build and run

```
xcodegen generate
open Vault.xcodeproj
```

- iPhone: pick the `Vault` scheme and your iPhone, then Run.
- Mac: pick the `VaultMac` scheme and My Mac, then Run. Move the built app to /Applications for daily use.

Let Xcode manage signing when it asks. Then create your vault on one device, write down the
recovery code, turn on Sync in Settings, and on the other device choose Join a vault and scan its QR code.
To add a Mac, choose "Already use Vault on your iPhone? Link this Mac" (or Settings, Sync, Join a vault from another
device). On the iPhone open Vault, Settings, Link a Mac or Browser, scan the Mac's QR code, type the check code shown
beside it, and confirm with Face ID. Type the 8-digit code the iPhone shows into the Mac, then choose a master password
for the Mac. Your saved recovery code keeps working.
Enter the saved recovery code and choose a master password for that device. A master password alone
cannot join a new device because the sync server does not publish a master-password wrap.

## 6. Turn on AutoFill

- iPhone: Settings, General, AutoFill and Passwords, turn on Vault.
- Mac: System Settings, General, AutoFill and Passwords, turn on Vault.

## 7. Chrome extension

1. In `chrome-extension/local.js`, set `SYNC` to `https://<your domain>/vault-sync/`.
2. In `chrome-extension/manifest.json`, set `host_permissions` to `https://<your domain>/vault-sync/*`.
3. In Chrome, open `chrome://extensions`, turn on Developer mode, click Load unpacked, and pick the `chrome-extension` folder.
4. Click the Vault button in Chrome's toolbar, then Link with iPhone. On the iPhone, open Vault, Settings, Link a Mac or Browser, scan the QR, and enter the 16-character check code shown beside the QR in the Chrome popup. Confirm with Face ID. Type the eight-digit code shown on the iPhone into the Chrome popup.

If an existing Chrome link asks to link again after a sync server update, repeat this QR flow.

Prefer Chrome to use the Mac app instead? Choose Use Vault on this Mac. Keep the `key` in
`manifest.json` so the extension ID matches the one in `Browser/main.swift` and `Mac/BrowserBroker.swift`.
If you remove or replace it, put your new extension ID in both files.

## 8. Move in from another app

Export from your old app, then in Vault choose **Import Passwords** (on the empty home screen or in
Settings on iPhone, or Settings on the Mac) and pick the file. Vault reads:

- Dashlane: Settings, Export data, Export to CSV (the .zip), or the older JSON export
- 1Password: File, Export, CSV
- Bitwarden: Tools, Export vault, as CSV or as JSON (not the encrypted JSON)
- LastPass: Advanced options, Export, CSV
- Chrome: Password Manager, Settings, Download file
- Apple Passwords: File, Export All Passwords

The review shows what is new, what is updated and what is skipped as already in Vault. Nothing is
overwritten: a login that has a different password in the file comes in as its own item. Delete the
export file afterwards, since it holds your passwords unprotected.

Google Authenticator: on iPhone, choose **Scan Authenticator Export** in Settings and scan the QR code
from Authenticator's Transfer accounts screen. Two-factor accounts from apps like Authy, which have no
export, move one at a time: turn 2FA off and on again on each site and scan the new QR code into the login.

## 9. Optional: let Claude fill a login

```
claude mcp add -s user vault -- /Applications/Vault.app/Contents/MacOS/vault-mcp
```

It is off until you turn it on in Vault's Claude access settings on the Mac. Claude asks Vault to fill a
login into the open Chrome tab and never sees the password. Each request shows a card on the Mac and
needs Touch ID. Letting Claude read a password as text is a separate switch, also off.

## Good to know

- There is no password reset without the recovery code. Keep it on paper. If you forget the master
  password, unlock with the recovery code; Vault then asks for a new master password and gives you a
  new recovery code.
- Make an encrypted backup from Settings, Backup and Export. It opens only with your master password
  or recovery code.
- Deleted items stay in the Trash for 30 days on all your devices.
- Vault has not had an independent security audit yet.
- Run every test with `scripts/test-all.sh` (test mode only, never your real vault). It needs the
  `local.yml` from step 2. Set `CFT` and `PLAYWRIGHT_MODULES` to include the Chrome tests.
- Release the Mac app with `scripts/release-mac.sh --notarize <profile>` after
  `xcrun notarytool store-credentials <profile>`.
