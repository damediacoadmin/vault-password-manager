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

## Firefox
The same code runs in Firefox 128 or later. `node scripts/build-firefox.mjs` makes
`build/firefox-extension/` and `build/vault-firefox.zip` with a Firefox manifest (add-on ID
`vault@damediaco.com`, a background page instead of a service worker, no offscreen page).

Loading it:
- **To try it now (until Firefox quits):** open `about:debugging#/runtime/this-firefox`, click
  **Load Temporary Add-on**, and pick `build/firefox-extension/manifest.json`.
- **To keep it:** regular Firefox only keeps signed add-ons. Sign it for free as an unlisted
  (self-distributed) add-on at addons.mozilla.org (Developer Hub, Submit a New Add-on, "On your own"),
  upload `build/vault-firefox.zip`, then open the signed `.xpi` it gives back in Firefox. Firefox
  Developer Edition or Nightly can also keep an unsigned one after setting `xpinstall.signatures.required`
  to false in `about:config`.

Linking with the iPhone works the same as in Chrome. To use the Vault app on this Mac instead, open
Vault on the Mac once after installing Firefox, so it can tell Firefox where its helper is. The helper
only answers when Firefox (checked by Mozilla's code signature) starts it for this add-on ID.

## Safari
The same code also ships inside the Mac app as a Safari web extension (`Safari/`, target
`VaultSafari`). Xcode copies this folder into it with a Safari manifest
(`scripts/build-safari-extension.sh`: a background page instead of a service worker, no offscreen
page, no Chrome key). It is signed and notarized with the app, so Safari needs no developer setting.

Turning it on: open Vault on the Mac once, then in Safari choose **Settings, Extensions** and tick
**Vault**. Allow it on the websites you want it to fill (or all websites).

How it connects: Safari sends the extension's messages only to Vault's own extension inside the app.
That extension is sandboxed and can reach only Vault's app group folder, where the Mac app listens on
`safari.sock`. The Mac app accepts only a process signed by the same team with the identifier
`com.damediaco.vault.mac.safari`, then applies the same pairing and rules as for Chrome. Linking
with the iPhone works the same as in Chrome.
