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
- In iPhone mode, five wrong master passwords are free, then Chrome waits 30 seconds, 1, 5 and
  15 minutes between tries. After 10 wrong tries in a row master-password unlock turns off until
  you scan the QR code again. Changing your master password on the iPhone or Mac does the same,
  so the old password never unlocks Chrome.
- 2FA codes are given only for the page's own site, or when you pick one in the Vault popup.
  Copying from the popup on a new tab, or on a page that is not https, asks first; filling is
  https only.
- Copied passwords and codes are cleared from the clipboard 60 seconds later, even with the
  popup closed (an alarm, and a hidden offscreen page that empties the clipboard).
- Login boxes inside open shadow roots (web components) are found and filled.
- Items in the Trash are never listed or filled. When Chrome merges the synced vault it keeps the
  Trash, and items trashed more than 30 days ago are deleted for good, the same as the apps.
- Custom fields on an item, and anything else Chrome does not use, are kept as they are when it
  saves or merges. Filling sends only the user name, password and 2FA code, never a custom field.

## Permissions
`nativeMessaging` (the Mac app), `storage`, `clipboardWrite` (copy), `idle` (lock when the Mac
locks), `alarms` and `offscreen` (clear the clipboard after 60 seconds). The extension has no `tabs`
or `clipboardRead` permission: the page address comes from each page's own frame, and the clipboard
is emptied after 60 seconds whatever it holds, since it cannot be read.
