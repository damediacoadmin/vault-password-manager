# Changelog

## 1.1 (build 3), Chrome extension 1.3.0

Not released yet. Built and tested locally in test mode only.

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
