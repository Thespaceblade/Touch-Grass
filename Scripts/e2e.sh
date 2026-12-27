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
log=$(mktemp /tmp/tg-e2e.XXXXXX)

# Signed to run locally, because Firebase Auth needs the keychain.
status=0
TEST_RUNNER_TG_E2E=1 xcodebuild test -project Touch-Grass.xcodeproj -scheme Touch-Grass \
  -destination "id=$id" -only-testing:Touch-GrassTests/ManhuntEndToEndTests \
  -parallel-testing-enabled NO -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  > "$log" 2>&1 || status=$?

grep -E '^E2E|❌|error:|Test Case.*(passed|failed|skipped)|\*\* ' "$log" || tail -40 "$log"
# A skipped test also exits 0, so insist on a real pass.
[ "$status" = 0 ] && grep -qE "testThreePhonesPlayManhunt\]' passed" "$log"
