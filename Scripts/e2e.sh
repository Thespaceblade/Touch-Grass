#!/bin/bash
# Plays Manhunt on three simulators against local Firebase emulators.
# Run inside: firebase emulators:exec --only auth,firestore --project demo-touch-grass Scripts/e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."

export TG_DIR=$(mktemp -d /tmp/tg-e2e.XXXXXX)
# Three of this Mac's own iPhone simulators, newest iOS first. They start with
# whatever is on them, so the app is removed first.
ids=($(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    found += [(int(m[1]), int(m[2]), d["name"], d["udid"]) for d in devices if m and d["name"].startswith("iPhone")]
newest = max(f[:2] for f in found)
print(*[f[3] for f in found if f[:2] == newest][:3])'))
[ "${#ids[@]}" = 3 ] || { echo "Need three iPhone simulators"; exit 1; }
say() { echo "[$(date +%T)] $*"; }

say "building"
# Signed to run locally, because Firebase Auth needs the keychain.
xcodebuild build-for-testing -project Touch-Grass.xcodeproj -scheme Touch-Grass \
  -destination "id=${ids[0]}" -derivedDataPath "$TG_DIR/build" -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  > "$TG_DIR/build.log" 2>&1 || { grep -A12 -E 'error:' "$TG_DIR/build.log" | head -60 || tail -40 "$TG_DIR/build.log"; exit 1; }
say "built; booting simulators"
app=$(awk '/PRODUCT_BUNDLE_IDENTIFIER/ && !/Tests/ { gsub(/[";]/, ""); print $3; exit }' Touch-Grass.xcodeproj/project.pbxproj)
trap 'for id in "${ids[@]}"; do xcrun simctl shutdown "$id" 2>/dev/null || true; done' EXIT
# One at a time: a small CI machine stalls booting three together.
for id in "${ids[@]}"; do
  xcrun simctl boot "$id" 2>/dev/null || true
  xcrun simctl bootstatus "$id" > /dev/null
  xcrun simctl uninstall "$id" "$app" 2>/dev/null || true
  say "booted $id"
done
say "playing"
run=$(ls "$TG_DIR"/build/Build/Products/*.xctestrun | head -1)

pids=(); i=0
for role in host guest1 guest2; do
  TEST_RUNNER_TG_E2E_ROLE=$role TEST_RUNNER_TG_E2E_DIR=$TG_DIR \
    xcodebuild test-without-building -xctestrun "$run" -destination "id=${ids[$i]}" \
    -only-testing:Touch-GrassTests/ManhuntEndToEndTests -parallel-testing-enabled NO \
    -resultBundlePath "$TG_DIR/$role.xcresult" > "$TG_DIR/$role.log" 2>&1 &
  pids+=($!); i=$((i + 1))
done

failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
for role in host guest1 guest2; do
  echo "=== $role"
  grep -E '^E2E|❌|error:|Test Case.*(passed|failed)|Executed|skipped' "$TG_DIR/$role.log" || tail -30 "$TG_DIR/$role.log"
done
say "done"
exit $failed
