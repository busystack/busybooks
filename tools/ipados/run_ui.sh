#!/bin/bash
# Run the standalone target with an external, unique output directory.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
out="$(python3 -c 'import pathlib, sys; print(pathlib.Path(sys.argv[1]).resolve())' "${1:?supply an external output directory}")"
case "$out/" in "$root/"*) echo 'Choose an output outside the checkout' >&2; exit 2;; esac
shift
umask 077
mkdir -p "$(dirname "$out")"
mkdir "$out"
options=()
if [[ "${SIMULATOR_ID:-}" ]]; then
  destination="platform=iOS Simulator,id=$SIMULATOR_ID"
else
  destination="platform=iOS,id=${DEVICE_ID:?provide DEVICE_ID or SIMULATOR_ID}"
  config="$root/ios/Runner.xcodeproj/xcuserdata/Development.xcconfig"
  options+=(-allowProvisioningUpdates "DEVELOPMENT_TEAM=$(awk '/^DEVELOPMENT_TEAM/{print $3}' "$config")" CODE_SIGN_STYLE=Automatic)
fi
for test in "${@:?specify at least one test method}"; do options+=("-only-testing:Probe/Probe/$test"); done
status=0
xcodebuild -project "$root/tools/ipados/ui/Probe.xcodeproj" -scheme Probe \
  -destination "$destination" -derivedDataPath "$out/build" \
  -parallel-testing-enabled NO -resultBundlePath "$out/run.xcresult" \
  "${options[@]}" test >"$out/run.log" 2>&1 || status=$?
grep -E '^(MEASURE|CAPTURE|Test Case)|: error:' "$out/run.log" || true
if [[ -f "$out/run.xcresult/Info.plist" ]]; then
  xcrun xcresulttool export attachments --path "$out/run.xcresult" --output-path "$out/images"
fi
exit "$status"
