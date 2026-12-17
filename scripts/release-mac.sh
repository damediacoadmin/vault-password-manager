#!/bin/bash
# Builds a Developer ID release of the Mac app: archive, check the signature, zip, and (only when
# you name a notarytool keychain profile) notarize, staple and check Gatekeeper.
#
#   scripts/release-mac.sh                     archive, verify the signature, zip; no upload
#   scripts/release-mac.sh --notarize PROFILE  also send to Apple's notary service with
#                                              `xcrun notarytool --keychain-profile PROFILE`
#
# Signing comes from local.yml (ignored by git): DEVELOPMENT_TEAM, and the VaultMac Release
# CODE_SIGN_IDENTITY ("Developer ID Application") and provisioning profile. Nothing secret is in
# this script; the notary password lives in your Keychain under the profile name
# (create it once with `xcrun notarytool store-credentials PROFILE`).
# Output: build/release/Vault-<version>-<build>.zip (notarized and stapled when --notarize is used).
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --notarize) PROFILE="${2:-}"; [ -n "$PROFILE" ] || { echo "--notarize needs a keychain profile name."; exit 2; }; shift 2 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1"; exit 2 ;;
  esac
done

[ -f local.yml ] || { echo "local.yml is missing: copy local.example.yml and fill in your team and Developer ID signing."; exit 1; }
xcodegen generate >/dev/null

AUTH=(-allowProvisioningUpdates)
if [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
  AUTH+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

setting() {   # effective Release build setting of VaultMac, as generated from project.yml + local.yml
  xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Release -showBuildSettings 2>/dev/null \
    | awk -v k="$1" '$1 == k && $2 == "=" { sub(/^[^=]*= /, ""); print; exit }'
}
VERSION=$(setting MARKETING_VERSION)
BUILD=$(setting CURRENT_PROJECT_VERSION)
TEAM=$(setting DEVELOPMENT_TEAM)
IDENTITY=$(setting CODE_SIGN_IDENTITY)
[ -n "$TEAM" ] || { echo "DEVELOPMENT_TEAM is empty in local.yml."; exit 1; }
case "$IDENTITY" in
  "Developer ID Application"*) ;;
  *) echo "The VaultMac Release signing identity in local.yml must be a Developer ID Application certificate."; exit 1 ;;
esac

OUT="build/release"
NAME="Vault-$VERSION-$BUILD"
ARCHIVE="$OUT/$NAME.xcarchive"
APP="$OUT/$NAME/Vault.app"
ZIP="$OUT/$NAME.zip"
rm -rf "$ARCHIVE" "$OUT/$NAME" "$ZIP"
mkdir -p "$OUT/$NAME"

echo "== Archiving Vault $VERSION ($BUILD)"
xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Release -archivePath "$ARCHIVE" -derivedDataPath "$OUT/dd" "${AUTH[@]}" archive \
  > "$OUT/$NAME-archive.log" 2>&1 || { tail -30 "$OUT/$NAME-archive.log"; exit 1; }
ditto "$ARCHIVE/Products/Applications/Vault.app" "$APP"

echo "== Checking the signature"
codesign --verify --deep --strict --verbose=2 "$APP"
info=$(codesign -dvv "$APP" 2>&1)
[[ "$info" == *"Authority=Developer ID Application"* ]] || { echo "Not signed with a Developer ID Application certificate."; exit 1; }
[[ "$info" == *"TeamIdentifier=$TEAM"* ]] || { echo "Signed by a different team than local.yml names."; exit 1; }
[[ "$info" == *"(runtime)"* ]] || { echo "Hardened runtime is off; notarization would fail."; exit 1; }
[[ "$info" == *"Timestamp="* ]] || { echo "The signature has no secure timestamp; notarization would fail."; exit 1; }
for tool in vault-mcp vault-chrome; do
  codesign --verify --strict "$APP/Contents/MacOS/$tool"
  tinfo=$(codesign -dvv "$APP/Contents/MacOS/$tool" 2>&1)   # captured first: grep -q would cut the pipe short
  [[ "$tinfo" == *"(runtime)"* ]] || { echo "$tool lacks the hardened runtime."; exit 1; }
done
echo "Signature OK: Developer ID, hardened runtime, timestamped, helpers signed."

if [ -z "$PROFILE" ]; then
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "== Not notarized (no --notarize profile given)."
  echo "Gatekeeper will refuse this copy on other Macs until it is notarized."
  echo "Zip: $ZIP"
  exit 0
fi

echo "== Notarizing with keychain profile \"$PROFILE\""
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"   # zip again so the download carries the stapled ticket
echo "== Done: $ZIP (notarized and stapled)"
