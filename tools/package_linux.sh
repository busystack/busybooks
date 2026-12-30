#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
results=$(python3 tools/qualification_output.py standalone)
flutter_bin=$(realpath "$(command -v "${BUSYBOOKS_FLUTTER_BIN:-flutter}")")
toolchain=$(python3 tools/release_metadata.py --toolchain --flutter-bin "$flutter_bin" |
  python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["toolchain"], indent=2))')
python3 tools/verify_vendor.py
python3 -m unittest discover -s test/tools -p '*_test.py'
"$flutter_bin" clean
"$flutter_bin" pub get --enforce-lockfile
"$flutter_bin" gen-l10n
python3 tools/check_analysis.py "$(dirname "$flutter_bin")/cache/dart-sdk/bin/dart"
"$flutter_bin" test
"$flutter_bin" build linux --release
python3 tools/verify_vendor.py --platform linux --bundle build/linux/x64/release/bundle --build-tree build/linux/x64/release
python3 tools/verify_distribution.py --platform linux --bundle build/linux/x64/release/bundle --output "$results"/distribution.json
receipt=build/linux/x64/release/bundle/share/busybooks/flutter-toolchain.json
mkdir -p "$(dirname "$receipt")"
printf '%s\n' "$toolchain" > "$receipt"
mkdir -p build/distributions
app_version=$(python3 tools/release_metadata.py | python3 -c 'import json,sys; print(json.load(sys.stdin)["releaseVersion"])')
artifact="build/distributions/busybooks-${app_version}-linux-x64.tar.gz"
package_epoch=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}
tar --sort=name --mtime="@${package_epoch}" --owner=0 --group=0 --numeric-owner -C build/linux/x64/release/bundle -cf - . | gzip -n > "$artifact"
python3 tools/release_metadata.py --toolchain-receipt "$receipt" --evidence "$results" --package "$artifact"
printf '%s\n' "$artifact"
