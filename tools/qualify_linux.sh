#!/usr/bin/env bash
# Complete Linux verification. Snap packaging follows this gate in CI.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/release/linux
exec > >(tee build/release/linux/verification.log) 2>&1
trap 'code=$?; printf "{\"exitCode\":%s,\"sourceRevision\":\"%s\"}\n" "$code" "$(git rev-parse HEAD)" > build/release/linux/automated-results.json' EXIT
flutter_bin=$(realpath "$(command -v "${BUSYBOOKS_FLUTTER_BIN:-flutter}")")
dart_bin="$(dirname "$flutter_bin")/cache/dart-sdk/bin/dart"
export PATH="$(dirname "$dart_bin"):$(dirname "$flutter_bin"):$PATH"
python3 tools/release_metadata.py --toolchain --flutter-bin "$flutter_bin" --evidence build/release/linux
python3 tools/verify_vendor.py
python3 -m unittest discover -v -s test/tools -p '*_test.py'
# Both native desktop integration tests are mandatory on the CI Linux host.
command -v gio
command -v gtk-update-icon-cache
lock_before=$(sha256sum pubspec.lock)
"$flutter_bin" pub get --enforce-lockfile
test "$(sha256sum pubspec.lock)" = "$lock_before"
"$flutter_bin" gen-l10n
"$dart_bin" format --output=none --set-exit-if-changed lib test tools
# Flutter 3.50 deprecates its embedded Material and Cupertino libraries. The
# locked desktop design system and generated localization still use those APIs.
"$flutter_bin" analyze --no-fatal-infos
"$flutter_bin" test
curl --fail --location --retry 3 https://github.com/w3c/epubcheck/releases/download/v5.4.0/epubcheck-5.4.0.zip --output "$RUNNER_TEMP/epubcheck.zip"
printf '%s  %s\n' 33350c61038e71dfb3d45a76aed04bf5481e6d5500cb780f6e98db8bbd15a28c "$RUNNER_TEMP/epubcheck.zip" | sha256sum --check -
unzip -q "$RUNNER_TEMP/epubcheck.zip" -d "$RUNNER_TEMP/epubcheck"
python3 tools/check_epub2_fixtures.py "$RUNNER_TEMP/epubcheck/epubcheck-5.4.0/epubcheck.jar"
"$dart_bin" run tools/storage_probe.dart
"$dart_bin" run tools/move_volume_probe.dart /tmp /dev/shm
"$dart_bin" run tools/cache_probe.dart
"$dart_bin" run tools/annotation_order_probe.dart
"$flutter_bin" build linux --release
python3 tools/verify_vendor.py --platform linux --bundle build/linux/x64/release/bundle --build-tree build/linux/x64/release
python3 tools/verify_distribution.py --platform linux --bundle build/linux/x64/release/bundle --output build/release/linux/distribution.json
python3 tools/probe_linux_mime.py build/linux/x64/release/bundle/share/mime
export BUSYBOOKS_COMIC_DECODER="$PWD/build/linux/x64/release/bundle/busybooks_comic_archive"
python3 tools/qualify_rar.py "$BUSYBOOKS_COMIC_DECODER"
"$dart_bin" run tools/format_probe.dart
"$dart_bin" run tools/format_resources_probe.dart
node tools/reader_logic_probe.mjs
xvfb-run -a dbus-run-session -- bash tools/probe_linux_input.sh
xvfb-run -a dbus-run-session -- bash tools/probe_linux_engines.sh
xvfb-run -a dbus-run-session -- bash tools/probe_linux_typography.sh
xvfb-run -a dbus-run-session -- bash tools/probe_linux_formats.sh
xvfb-run -a dbus-run-session -- bash tools/probe_linux_format_review.sh
xvfb-run -a dbus-run-session -- bash tools/probe_linux_format_review.sh --regions
# A missing browser must fail instead of silently skipping this existing check.
test -x /usr/bin/google-chrome
node --experimental-websocket tools/probe_chromium_format_review.mjs
xvfb-run -a dbus-run-session -- python3 tools/probe_linux_opening.py
test "$(sha256sum pubspec.lock)" = "$lock_before"
