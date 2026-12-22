# Changelog

## 1.1 (build 13)

- Safari web extension inside the Mac app, built from the same extension code as Chrome and Firefox. It talks to the Mac app over a socket in the app's group folder that only Vault's own signed Safari extension may use. Turn it on in Safari Settings, Extensions. Filling in real Safari has not been tested yet.
- Spanish for iPhone, iPad, Mac, AutoFill and the browser extensions. Dates of birth follow the region (day first in Spain and Mexico). Counts agree in number ("1 elemento", "11 elementos"). Not yet reviewed by a native speaker.
- Mac accessibility: every field and control on the main Mac screens has a name VoiceOver can read, checked by an off-screen test; new Mac screen tests for add, edit, trash and restore, import and erase.
- Sync server: optional sign-up code (`SIGNUP_CODE` secret) so only devices that know it can create a vault on a self-hosted server. Off by default.
- Designs only, nothing built: shared vaults (SHARING_DESIGN.md) and the switch-on plan for field-level merge (SYNC_MERGE_DESIGN.md).

## 1.1 (build 12)

- Encrypted file attachments, sealed on the device in chunks before they reach the sync server.
- Firefox add-on, light theme, tags, iPad layout, your own sync server address in Settings.
- A synced vault nobody has used for 400 days is removed from the server.
- Accessibility fixes on iPhone and iPad found by automated audits.

## 1.1 (build 11), Chrome extension 1.4.0

- Linking Chrome needs no typing either. Click the Vault button in Chrome, then Link with iPhone, and scan the code with the iPhone. Both show the same 6-digit number; tap They Match, Link with Face ID on the iPhone and click They Match in the popup. The typed codes are under Other ways to link. Reload the extension in Chrome after updating.
- A new Mac or Chrome linked by QR code now gets the iPhone's marker of the newest vault version, so the sync server cannot hand it an older copy.
- GitHub's automatic iPhone tests now run on Xcode 27.

## 1.1 (build 10)

- Linking a Mac needs no typing. Scan the Mac's QR code with the iPhone; both screens show the same 6-digit number. Tap They Match, Link with Face ID on the iPhone and click They Match on the Mac. The Mac then unlocks with Touch ID or the same master password as the iPhone, keeps the same recovery code, and turns on sync. The typed check code, 8-digit code, pairing code and separate Mac master password are gone; the sync code stays under Other ways to link on the Mac. Older Vault on the Mac is detected and the iPhone says to update it.
- The iPhone no longer gives up when the last sync did not finish but the vault is already on the sync server, retries a busy or briefly unreachable server, and shows a step code on every error (L2 no answer from the Mac, L3 not synced, L4 server, L5 code used, L6 expired, L7 numbers did not match, L8 bad link). The Mac shows when the iPhone has connected and offers a fresh code if the iPhone stops halfway.

## 1.1 (build 9)

- Fixed: linking a Mac could fail right after Face ID with "Could not reach the sync server", and nothing reached the Mac. The iPhone asked for a sync before sending, but when a sync was already running (turning Sync on starts one, and Vault pulls every 30 seconds) that request returned at once and the link read the state from before the sync. It now waits for a sync to finish. A unit test shows the old call seeing "syncing".
- Link errors now say which step failed and show a short code (L3 sync not finished, L4 server refused, with its status), and every step is in the iPhone's step log under Settings, Sync.

- Fixed: on iPhone, Settings, Sync, Link a Mac or Browser closed by itself, and after a scan the check code screen never appeared. The link, join, rotate and delete screens were attached to a Settings list section, which the list can rebuild while a screen is up. They are now attached to the Settings screen itself, and the link attempt keeps its own state. A UI test (VaultUITests, e2e/ui_link_flow_test.mjs) drives the real screens in the simulator: scan, check code, Face ID, and the Mac receiving the hand-off.

- Linking a Mac: if the iPhone camera will not read the Mac's QR code, tap Type a Code Instead and enter the 10-character pairing code shown under it. The 16-character check code is still required, so a person who sees the pairing code cannot link their own device.
- The QR scanner picks the camera that focuses up close, keeps focusing, has a light button and tap to focus, and says when camera access is off with a button to Settings.
- Settings, Sync shows the steps of the last scan or link attempt (no codes or passwords), so a failed scan can be explained.

### New
- Link a Mac by QR code: on the Mac choose Link this Mac, scan the code with Vault on the iPhone
  (Settings, Link a Mac or Browser), type the Mac's check code on the iPhone, confirm with Face ID,
  then type the iPhone's 8-digit code on the Mac and choose a master password for the Mac. Typing
  the sync code and recovery code still works under Use a sync code instead.

## 1.1 (build 3), Chrome extension 1.3.0

### New
- Trash: deleted items stay 30 days on every device, with Restore, Delete Now, Empty Trash and an
  Undo bar right after deleting. Trashed items are hidden from lists, AutoFill, Chrome, Health and
  the AI helper.
- Import from 1Password, Bitwarden (CSV or unencrypted JSON), LastPass, Chrome and Apple Passwords,
  and Google Authenticator transfer QR codes. Duplicates are skipped and passwords already in Vault
  are never replaced. The review shows new, updated and skipped counts.
- Custom fields on any item, logins and notes included. Name them and mark private ones Hidden.
- Passkeys are listed on each item (site, user name, created date) with Remove.
- Sort by name, recently used or recently changed, filter by collection, and swipe a row to copy
  its password, favorite it or delete it.
- Open Website from a login.
- iPhone first run: Import Passwords and Add a Login on the empty screen, and a Turn on AutoFill
  step that shows whether Vault is turned on.
- Mac: Password Generator window (Option-Command-G), and Erase Vault from This Mac in Settings.
- Encrypted backup and restore, and an unencrypted CSV or JSON export behind a warning and
  re-authentication.
- Forgot master password: unlock with the recovery code, then set a new master password and get a
  new recovery code.

### Changed
- Claude access is off for new installs. It fills logins into Chrome without showing Claude the
  password; reading as text is a separate switch, also off.
- Chrome limits wrong master password tries and stops accepting an old master password after a
  change.
- Larger text sizes: filter tabs scroll, names and Settings rows wrap, and lists clear the tab bar.
- Text fields and switches have stronger borders, and Increase Contrast makes them and secondary
  text brighter.
- Cancel asks before discarding unsaved changes, and an empty item cannot be saved. Deleting on the
  Mac asks first.
- Sync uploads only when something changed. Sync server limits per vault and per network address.
- The home list does its sorting and health counts once per change instead of on every redraw.

### Fixed
- AutoFill and the app no longer overwrite each other's saves.
- Editing a login keeps every website and app link.
- The breach check says what it checked and asks before the first one.
- The Mac clipboard is concealed, stays on this Mac and clears after 60 seconds.
- Mac concurrency warnings; strict concurrency checking is now on (targeted).

### For developers
- `scripts/test-all.sh` runs every test locally in test mode.
- GitHub Actions workflow for the worker check, Node end-to-end tests, iOS unit tests and an
  unsigned Mac build.
- `scripts/release-mac.sh` for Developer ID archive, signature checks, zip and optional notarization.

## 1.0 (build 2)

First version: iPhone and Mac apps, AutoFill, passkeys, one-time codes, Chrome extension, Dashlane
import, end-to-end encrypted sync and optional Claude access on Mac.
