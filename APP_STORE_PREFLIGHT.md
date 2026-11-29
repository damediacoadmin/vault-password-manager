# App Store preflight, Vault 1.0 (build 2)

Checked on November 28, 2026 against the checklist in github.com/ilan-uzan/app-store-preflight (App Review Guidelines dated October 16, 2026, plus App Store Connect rules). I read the checklist and checked the code by hand. The repo's own scripts were not run (my safety settings blocked running outside code), so every verdict below comes from reading the project and building it.

## Bottom line

- **iPhone app: close.** After the fixes on branch `app-store-preflight`, the code side passes. It still can't be submitted until there is a live privacy policy page, a support page, a unique App Store name, and the App Store Connect forms are filled in.
- **Mac app: would be rejected from the Mac App Store as built.** It isn't sandboxed and it writes into Chrome's and Claude Code's settings. That's fine for the Developer ID (download from a website) build it's set up for today, but it's not allowed in the Mac App Store. Getting it in would mean redesigning the Chrome and Claude features.

## Fixed in code (branch `app-store-preflight`, not pushed)

| Item | Was | Now |
|---|---|---|
| Privacy manifest (required since May 2024) | Missing from all four bundles | Added to iPhone app, iPhone AutoFill, Mac app, Mac AutoFill. Says no tracking and no data collected, and lists the one sensitive API used (UserDefaults, reason CA92.1, the app's own settings). Checked that it ends up inside each built app. |
| Mac encryption answer (ITSAppUsesNonExemptEncryption) | Missing, so every upload would ask the export questions | Set to NO, the same as the iPhone app (see export section) |
| Privacy policy link inside the app (5.1.1(i)) | None | Settings shows "Privacy policy" and "Help and support" links, on iPhone and Mac, once you set the addresses in local.yml (VAULT_PRIVACY_URL, VAULT_SUPPORT_URL). They stay hidden while empty, so nothing links to a page that doesn't exist yet. |

Both the iPhone and Mac apps build cleanly with these changes. I haven't viewed the new Settings links on screen.

## iPhone app and AutoFill extension

| Check | Verdict | Notes |
|---|---|---|
| Built with the current SDK (Xcode 26 or later) | PASS | Xcode 27 installed. Minimum iOS 17 is above the iOS 13 floor. |
| Privacy manifest and required-reason APIs | FIXED | Only UserDefaults is used. No file dates, uptime, disk space or keyboard lists. |
| Third-party SDKs that need manifests | PASS | None. Apple frameworks only. |
| Camera usage text | PASS | Clear and specific: QR codes, cards and licenses, read on the phone. |
| Face ID usage text | PASS | Present in both the app and the AutoFill extension. |
| Other permission texts | PASS | No other permissions are used. |
| AutoFill / passkey extension setup | PASS | Right extension type, entitlement on both targets, the shared keychain group, and all the passkey, one-time code and save/generate password handlers are in place. |
| Credential Exchange (import from other managers) | PASS | Declared, and the app handles the incoming hand-off. |
| Export compliance (AES-256-GCM) | PASS, plus 2 questions for you | All encryption comes from Apple's own CryptoKit and CommonCrypto, and the app bundles no outside crypto code. Apple's table says apps whose encryption is "limited to that within the Apple operating system" don't need to upload documents, so NO is the right answer. **For you:** (1) a password manager may still owe the US government a once-a-year self-classification report; (2) France specifically controls "Secure Storage" apps, so if you sell in France, check whether you owe the French declaration. Both are legal calls Apple leaves to you. |
| Account deletion (5.1.1(v)) | Doesn't apply, now covered anyway | There's no sign-up, email or login. Sync works off a key made from the vault itself. Settings now has "Delete synced copy" in the Sync section, and Erase offers "Erase and delete synced copy". Both remove the encrypted copy from the sync server and turn sync off. Tested against a local sync server with a throwaway vault, 9 of 9 checks passed. |
| Sign in with Apple (4.8) | Doesn't apply | No third-party sign-in. |
| In-app purchases (3.1) | Doesn't apply | Free, nothing to buy. |
| Works without logging in / demo account (2.1) | PASS | A reviewer can create a vault on the spot. Mention in the review notes that sync is optional. |
| Test and demo code kept out of the store build (2.3.1) | PASS | The demo filler and test mode only exist in Debug builds. |
| Private APIs (2.5.1) | PASS | Nothing found. The swipe-to-hide-keyboard feature uses a normal gesture. |
| Downloading code (2.5.2) | PASS | None. |
| Debug-looking panels in Settings (2.1 / 2.2) | WARN | "Last AutoFill request" and "Last transfer from another app" show raw diagnostic lines. A reviewer might see them as unfinished. Consider hiding them in the store build. I left them because you use them on your own builds. |
| App icon | PASS | 1024 by 1024, no transparency. |
| iPad (2.4.1) | MANUAL | The app is iPhone only. Apple still runs it on iPads in compatibility mode, so give it a quick run on an iPad simulator before you submit. |
| Network calls disclosed | MANUAL | Besides your sync server, the app sends the first 5 characters of a password's hash to Have I Been Pwned (the Health check), and the AutoFill extension looks up the requesting app's name on Apple's iTunes lookup. Neither reveals passwords, but both belong in the privacy policy. |
| App Privacy label in App Store Connect | MANUAL | Likely "Data Not Collected", since the server only ever holds an encrypted blob you can't read. Confirm what Cloudflare logs (IP addresses) before you answer. |
| Fonts license | PASS | IBM Plex under the Open Font License, notice included. |
| Dashlane mentions (5.2) | PASS | Used only to describe importing. Keep "Dashlane" out of the app name and keywords. |

## Mac app (Mac App Store)

| Check | Verdict | Notes |
|---|---|---|
| App Sandbox (2.4.5(i)) | FAIL | The main Mac app has no sandbox setting. Only the AutoFill extension is sandboxed. |
| Writes outside its own space (2.4.5(i)) | FAIL | At launch it writes a file into Chrome's NativeMessagingHosts folder, and its sockets live in ~/Library/Application Support/Vault. |
| Changes other apps' settings (2.4.5(i)) | FAIL | "Claude access" runs the `claude` command in a shell to add Vault to Claude Code's settings. |
| Installs code in shared places (2.4.5(ii)) | FAIL | The Chrome helper is registered in Chrome's folder, and Chrome starts it without going through the app. |
| Privacy manifest / encryption answer | FIXED | Same as iPhone. |
| Auto-launch, root access, license keys, own updater | PASS | None of these. |
| Menu bar, Touch ID, AutoFill extension | PASS | Nothing against the rules. |

**What this means:** the Developer ID build you have set up (signed, notarized, downloaded from your site) is allowed to do all of this. The Mac App Store version would need the Chrome connection and Claude access redesigned, or left out of that version. My recommendation is to keep the Mac app on Developer ID and send only the iPhone app to the App Store.

## Still needed before any submission (your side)

1. **Privacy policy page** at a public web address. It should cover the sync server, the Have I Been Pwned check and the Apple lookup. Put the address in App Store Connect and in local.yml.
2. **Support page** at a public web address, also required by App Store Connect.
3. **A unique app name.** "Vault" by itself is almost certainly taken. Something like "Vault: Password Manager" plus a fallback.
4. **App Store Connect forms:** App Privacy label, age rating (likely 4+), screenshots, description, the export answers above, and review notes saying no account is needed and sync is optional.
5. **Release signing:** local.yml currently signs the iPhone release build for Ad Hoc. Store uploads need an App Store distribution profile.

Nothing has been submitted or uploaded to Apple, and nothing has been pushed to GitHub.
