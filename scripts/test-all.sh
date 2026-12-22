#!/bin/bash
# Runs every Vault test on this Mac, in test mode only. It never opens the real vault:
# the apps run as Debug builds with VAULT_TEST_MODE=1 (own Keychain service, own socket folder)
# and sync goes to a local worker on 127.0.0.1:8787.
#
#   scripts/test-all.sh
#
# Needs: Xcode, xcodegen, Node, Python 3, and a filled-in local.yml (signing team).
# Optional environment:
#   VAULT_SIM_ID          simulator to test on (default: an available iPhone on iOS 27.0)
#   VAULT_UI_SIM          simulator for the iPhone screen tests (e2e/ui_link_flow_test.mjs); skipped if unset
#   CFT                   Chrome for Testing binary, for the Chrome tests
#   PLAYWRIGHT_MODULES    a node_modules folder that holds playwright-core, for the Chrome tests
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID   App Store Connect API key, if Xcode needs it to sign
# Chrome tests are skipped (and say so) when CFT or playwright-core is missing.
set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd)
SYNC_URL="http://127.0.0.1:8787/vault-sync/v/"
DD="$ROOT/build/security-audit-dd"     # the e2e scripts look for the Debug Mac app here
APP="$DD/Build/Products/Debug/Vault.app/Contents/MacOS/Vault"
WORK=$(mktemp -d -t vault-test-all)
PASS=0; FAIL=0; SKIP=0; FAILED=""
WRANGLER_PID=""; LINKED_MODULES=""

note() { printf '\n== %s\n' "$*"; }
result() {   # name, exit code
  if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); echo "PASS $1"
  else FAIL=$((FAIL + 1)); FAILED="$FAILED $1"; echo "FAIL $1 (log: $WORK/$1.log)"; fi
}
skip() { SKIP=$((SKIP + 1)); echo "SKIP $1: $2"; }
cleanup_vault() { [ -x "$APP" ] && VAULT_TEST_MODE=1 VAULT_TEST_CLEANUP=1 "$APP" >/dev/null 2>&1; true; }
finish() {
  cleanup_vault
  [ -n "$WRANGLER_PID" ] && kill "$WRANGLER_PID" 2>/dev/null && pkill -f "wrangler dev --local --port 8787 --persist-to $WORK" 2>/dev/null
  [ -n "$LINKED_MODULES" ] && rm -f "$ROOT/e2e/node_modules"
  rm -rf "$WORK/wrangler-state"
}
trap finish EXIT

AUTH=(-allowProvisioningUpdates)
if [ -n "${ASC_KEY_PATH:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
  AUTH+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

note "Project"
[ -f local.yml ] || { echo "local.yml is missing: copy local.example.yml and fill in your team."; exit 1; }
xcodegen generate >/dev/null || exit 1

note "Sync worker type check"
if [ ! -d sync-worker/node_modules ]; then (cd sync-worker && npm install --no-audit --no-fund --no-package-lock --silent) || exit 1; fi
(cd sync-worker && npx --no-install tsc -p .) > "$WORK/worker-tsc.log" 2>&1; result worker-tsc $?

note "Local sync worker"
if curl -s -o /dev/null "http://127.0.0.1:8787/"; then
  echo "A worker is already listening on 8787; using it. Restart it with a clean .wrangler folder if the per-IP limit trips."
else
  (cd sync-worker && npx --yes wrangler dev --local --port 8787 --persist-to "$WORK/wrangler-state" > "$WORK/wrangler.log" 2>&1) &
  WRANGLER_PID=$!
  for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:8787/" && break; sleep 1; done
  curl -s -o /dev/null "http://127.0.0.1:8787/" || { echo "The local worker did not start (see $WORK/wrangler.log)."; exit 1; }
fi

note "iOS unit tests"
SIM="${VAULT_SIM_ID:-}"
if [ -z "$SIM" ]; then
  SIM=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
ids = [x["udid"] for rt, devs in d.items() if rt.endswith("iOS-27-0") for x in devs if x["name"].startswith("iPhone")]
print(ids[0] if ids else "")')
fi
if [ -z "$SIM" ]; then
  skip ios-unit "no iPhone simulator on iOS 27.0 (set VAULT_SIM_ID)"
else
  xcrun simctl boot "$SIM" 2>/dev/null; xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1
  TEST_RUNNER_VAULT_TEST_MODE=1 TEST_RUNNER_VAULT_TEST_SYNC_URL="$SYNC_URL" \
    xcodebuild test -project Vault.xcodeproj -scheme Vault -destination "id=$SIM" \
    -derivedDataPath "$ROOT/build/test-all-ios-dd" "${AUTH[@]}" > "$WORK/ios-unit.log" 2>&1
  code=$?
  grep -E "Executed [0-9]+ tests" "$WORK/ios-unit.log" | tail -1
  result ios-unit $code
fi

note "Mac app (Debug, test mode)"
xcodebuild -project Vault.xcodeproj -scheme VaultMac -configuration Debug -derivedDataPath "$DD" "${AUTH[@]}" build \
  > "$WORK/mac-build.log" 2>&1
result mac-build $?

export VAULT_TEST_APP="$APP"
if [ -n "${VAULT_UI_SIM:-}" ]; then
  note "iPhone screen tests (build)"
  export VAULT_UI_DD="$ROOT/build/test-all-ui-dd"
  xcodebuild build-for-testing -project Vault.xcodeproj -scheme VaultUI -destination "id=$VAULT_UI_SIM" \
    -derivedDataPath "$VAULT_UI_DD" "${AUTH[@]}" > "$WORK/ui-build.log" 2>&1
  result ui-build $?
fi

note "End-to-end tests"
CHROME_OK=1; CHROME_WHY=""
if [ -z "${CFT:-}" ] || [ ! -x "${CFT:-}" ]; then CHROME_OK=0; CHROME_WHY="set CFT to a Chrome for Testing binary"; fi
if [ ! -e e2e/node_modules/playwright-core ]; then
  if [ -n "${PLAYWRIGHT_MODULES:-}" ] && [ -d "$PLAYWRIGHT_MODULES/playwright-core" ] && [ ! -e e2e/node_modules ]; then
    ln -s "$PLAYWRIGHT_MODULES" e2e/node_modules; LINKED_MODULES=1
  else
    CHROME_OK=0; CHROME_WHY="set PLAYWRIGHT_MODULES to a node_modules folder with playwright-core"
  fi
fi
FIREFOX_BIN="${FIREFOX:-/Applications/Firefox.app/Contents/MacOS/firefox}"
[ -x "$FIREFOX_BIN" ] && node scripts/build-firefox.mjs > "$WORK/firefox-build.log" 2>&1
for t in e2e/*_test.py e2e/*_test.mjs; do
  n=$(basename "$t")
  if grep -q "launchFirefox" "$t" && [ ! -x "$FIREFOX_BIN" ]; then skip "$n" "Firefox is not installed (set FIREFOX to its binary)"; continue; fi
  if grep -q "CFT" "$t" && [ "$CHROME_OK" -eq 0 ]; then skip "$n" "$CHROME_WHY"; continue; fi
  if grep -q "security-audit-dd" "$t" && [ ! -x "$APP" ]; then skip "$n" "the Debug Mac app did not build"; continue; fi
  if grep -q "VAULT_UI_SIM" "$t" && [ -z "${VAULT_UI_SIM:-}" ]; then skip "$n" "set VAULT_UI_SIM to a booted iOS 27.0 simulator for the iPhone screen tests"; continue; fi
  cleanup_vault
  # The worker allows 60 new link codes an hour from one address, and the link tests together use
  # more than that. Give each test that makes links (or checks the limits) a fresh local worker.
  # The expiry test needs a worker with a short "unused" time; the test after it gets a normal one again.
  # The sign-up test needs a worker that asks for a sign-up code.
  VARS=""; grep -q "worker_expiry" <<<"$n" && VARS="--var TEST_UNUSED_MS:8000"
  grep -q "worker_signup" <<<"$n" && VARS="--var SIGNUP_CODE:test-signup-code"
  if [ -n "$WRANGLER_PID" ] && { grep -qE "link|worker_size|worker_limits|worker_expiry|worker_signup" <<<"$n" || [ "${PREV:-}" = expiry ]; }; then
    kill "$WRANGLER_PID" 2>/dev/null; pkill -f "wrangler dev --local --port 8787 --persist-to $WORK" 2>/dev/null
    pkill -f "workerd.*$WORK" 2>/dev/null
    for _ in $(seq 1 20); do curl -s -o /dev/null "http://127.0.0.1:8787/" || break; sleep 1; done
    rm -rf "$WORK/wrangler-state"
    (cd sync-worker && npx --yes wrangler dev --local --port 8787 --persist-to "$WORK/wrangler-state" $VARS > "$WORK/wrangler.log" 2>&1) &
    WRANGLER_PID=$!
    for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:8787/" && break; sleep 1; done
  fi
  PREV=""; [ -n "$VARS" ] && PREV=expiry
  case "$t" in
    *.py) VAULT_TEST_MODE=1 VAULT_TEST_SYNC_URL="$SYNC_URL" python3 "$t" > "$WORK/$n.log" 2>&1 ;;
    *) VAULT_TEST_MODE=1 VAULT_TEST_SYNC_URL="$SYNC_URL" node "$t" > "$WORK/$n.log" 2>&1 ;;
  esac
  result "$n" $?
done

note "Summary"
echo "$PASS passed, $FAIL failed, $SKIP skipped. Logs: $WORK"
[ "$FAIL" -eq 0 ] || { echo "Failed:$FAILED"; exit 1; }
