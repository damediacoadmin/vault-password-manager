# Vault for Chrome

Fills, saves and generates passwords and 2FA codes in Google Chrome. In Mac mode it talks to
Vault through a signed helper (`vault-chrome`, inside Vault.app) using Chrome native messaging.
In iPhone-linked mode it keeps an encrypted vault and an encrypted master-password key wrap in
Chrome local storage. The decrypted key stays in Chrome session storage while unlocked.

## Two ways to connect
- **Link with iPhone (recommended):** click Link with iPhone in the extension, then in Vault on the
  iPhone open Settings, Link Chrome, scan the QR code, type the 16-character code shown in the Chrome
  popup on your phone before Face ID, then type the code shown on your iPhone into Chrome.
  Chrome keeps its own end-to-end encrypted copy of the vault in sync and does not need the Mac app.
  The server stores only the recovery-code wrap. Chrome gets its master-password wrap inside the
  encrypted phone handoff, never from the sync endpoint.
- **Use Vault on this Mac:** the steps below.

## Use Vault on this Mac
1. Open Vault on your Mac once (it tells Chrome where the helper is).
2. In Chrome go to `chrome://extensions`, switch on Developer mode, click **Load unpacked**
   and choose this `chrome-extension` folder.
3. Click the Vault button in Chrome's toolbar, then **Connect to Vault**. Check the code
   matches the card on your Mac, click Connect and use Touch ID.

## How it stays safe
- Only Google Chrome (checked by code signature) running this extension (fixed ID
  `cmjgeknhijfgeipkkclkdnmblamegcpm`) can start the helper, and only the signed helper can
  reach Vault's private socket.
- Each browser is paired once with a matching code and Touch ID; every request carries the
  pairing key, which Vault checks against a stored hash.
- In Mac mode, Chrome only receives names and usernames for the site you are on. Filling or copying
  a login saved for a different site needs Touch ID. In iPhone mode, the unlocked extension can
  decrypt the synced vault; a different-site fill asks for the master password.
- The site address always comes from Chrome, never from the page. The login list is drawn in
  an extension frame the page cannot read.
- No list, export or dump command exists.
