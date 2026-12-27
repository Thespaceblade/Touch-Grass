#!/bin/bash
# Plays Manhunt on three simulators against local Firebase emulators.
# Run inside: firebase emulators:exec --only auth,firestore --project demo-touch-grass Scripts/e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."

export TG_DIR=$(mktemp -d /tmp/tg-e2e.XXXXXX)
runtime=$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
r = [x for x in json.load(sys.stdin)["runtimes"] if x["identifier"].split(".")[-1].startswith("iOS")]
print(max(r, key=lambda x: [int(n) for n in x["version"].split(".")])["identifier"])')
type=$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
print([d for d in json.load(sys.stdin)["devicetypes"] if d["name"].startswith("iPhone 1") and "Pro" not in d["name"]][-1]["identifier"])')

ids=()
trap 'for id in "${ids[@]}"; do xcrun simctl delete "$id" || true; done' EXIT
for role in host guest1 guest2; do
  id=$(xcrun simctl create "tg-e2e-$role" "$type" "$runtime"); ids+=("$id")
  xcrun simctl boot "$id"
done
for id in "${ids[@]}"; do xcrun simctl bootstatus "$id" >/dev/null; done

# Signed to run locally, because Firebase Auth needs the keychain.
xcodebuild build-for-testing -project Touch-Grass.xcodeproj -scheme Touch-Grass \
  -destination "id=${ids[0]}" -derivedDataPath "$TG_DIR/build" -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
  > "$TG_DIR/build.log" 2>&1 || { grep -E 'error:' "$TG_DIR/build.log" || tail -40 "$TG_DIR/build.log"; exit 1; }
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
exit $failed
