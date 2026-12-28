#!/bin/bash
# Plays a three-player Manhunt game in one simulator against local Firebase emulators.
# Run inside: firebase emulators:exec --only auth,firestore --project demo-touch-grass Scripts/e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."

id=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    found += [(int(m[1]), int(m[2]), d["name"], d["udid"]) for d in devices if m and d["name"].startswith("iPhone")]
print(max(found)[3])')
work=$(mktemp -d /tmp/tg-e2e.XXXXXX)
log=$work/test.log
say() { echo "[$(date +%T)] $* (load $(sysctl -n vm.loadavg))"; }
# Signed to run locally, because Firebase Auth needs the keychain.
common=(-project Touch-Grass.xcodeproj -scheme Touch-Grass -destination "id=$id"
  -derivedDataPath "$work/build" -skipPackagePluginValidation
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)

say building
xcodebuild build-for-testing "${common[@]}" > "$work/build.log" 2>&1 ||
  { grep -E 'error:' "$work/build.log" | head -40 || tail -40 "$work/build.log"; exit 1; }

say "booting simulator"
xcrun simctl boot "$id" 2>/dev/null || true
xcrun simctl bootstatus "$id" > /dev/null
# A new simulator keeps the machine busy after booting. Let it settle, up to five minutes.
for _ in $(seq 1 30); do
  [ "$(sysctl -n vm.loadavg | awk -v n="$(sysctl -n hw.ncpu)" '{ print ($2 < n * 1.5) }')" = 1 ] && break
  sleep 10
done

say playing
status=0
TEST_RUNNER_TG_E2E=1 xcodebuild test-without-building "${common[@]}" \
  -only-testing:Touch-GrassTests/ManhuntEndToEndTests -parallel-testing-enabled NO \
  > "$log" 2>&1 || status=$?
say finished

grep -E '^E2E|❌|error:|Test Case.*(passed|failed|skipped)|\*\* ' "$log" || tail -40 "$log"
# A skipped test also exits 0, so insist on a real pass.
if [ "$status" = 0 ] && grep -qE "testThreePhonesPlayManhunt\]' passed" "$log"; then exit 0; fi

echo "--- app's Firestore log"; grep 'FirebaseFirestore' "$log" | cut -c1-300 | head -60 || true
echo "--- Firestore emulator log"; tail -40 firestore-debug.log 2>/dev/null | cut -c1-300 || true
exit 1
