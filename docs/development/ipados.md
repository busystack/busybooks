# iPadOS development

Milestone 1 runs the shared Flutter Home, Settings and collection workspace on
iPad. Choose **Create Collection** to name an empty collection. Use **Home** to
return, **Open Collection** to list saved collections, or the Recent sidebar to
reopen one. In a narrow window, **Show Sidebar** exposes Recent and collection
management. Settings includes System, Light and Dark appearance, system or
English/German language, and the system reduced-motion status.

Milestone 3 connects the [native reader](ipados-reader.md) to
[Files and the shared catalog](ipados-files.md). Choose **Open Book** at
Home or **Add Books** inside a collection. Recent and collection entries
retain access to the original when the provider permits it.

Milestone 4 enables the [adaptive reading workspace](reading-workspace.md),
annotation notes, scoped search and reading appearance. See the
[reading guide](../../README.md#reading-on-ipad). This is a development build
with incomplete device qualification. CBR, moves, backup/restore, speech,
system font discovery, iPhone, multiple app windows, cloud sync and
distribution remain outside this build.

### Milestone 4 qualification status

On 29 December 2026 the development-signed Release opened the nine
disposable format cases on iPadOS 26.7.3. The test window retained its
passage between 1194 × 834 and 375 × 486. The compact note editor accepted
input above the software keyboard. The simulator runs used iPadOS 27.3
on A16, 13-inch Pro and mini. The wide reader passed one automated
accessibility audit. Manual VoiceOver, enlarged text, selection handles
and external input still need qualification.

The Linux ARM64 Flutter suite passed 649 cases with three skips. On macOS
the same 360 tests failed before and after the work, with 283 and 286
passes respectively and four skips. The Linux shutdown defect is still
open. No Linux x64 or native Windows host was available. The device
Profile runs recorded long frame spans during automated keyboard entry.
Performance, write failures, interrupted sessions and the full regression
matrix remain open. See the local report for evidence and limits.

### Reader checks

Run the simulator and signed-device procedures below with the normal
`lib/main.dart` entry point. Use disposable copies from the
[Files fixture set](ipados-files.md). Keep evidence, device identifiers,
development overrides and any temporary timing collector out of Git.
Run the focused tests alongside the full suite.

```sh
flutter test --no-pub test/src/ipados_test.dart test/src/ipados_workspace_test.dart \
  test/src/native_menu_service_test.dart test/src/appearance_menu_test.dart \
  test/src/document_access_test.dart test/src/desktop_presentation_architecture_test.dart
```

Repeat at full width and 375 × 486. Toggle the sidebar, jump, search while
typing, select text, confirm and cancel regions, edit a multiline note and
relaunch. Compare the saved book ID, anchor, note, current location and
original file digest. Test unavailable files with the existing Locate
procedure. Test enlarged text, VoiceOver, keyboard composition, pointer and
Pencil separately. XCTest gestures do not certify those input methods.

For comparisons use Profile on the same physical iPad, same fixture and
starting anchor. Record Flutter build, raster and total frame spans with
[DevTools](https://docs.flutter.dev/perf/ui-performance) and sample the app
and WebKit separately with Instruments. Record the reported refresh rate.
Keep automation time distinct from app latency. Report the actual samples
and any missing scenarios in `evidence/ipados/milestone4/report.md`.

## Toolchain and runner

Use official Flutter **3.50.4** stable (framework `fd84ba6db8`) and bundled
Dart **3.14.4** with the checked-in lockfile. The verified Mac used Xcode
**27.3** (27C47), the iOS 27.3 SDK and the iOS 27.3 simulator runtime (24C64).
Install Xcode and the iOS runtime under Xcode Settings → Components. Create
an iPad in Devices and Simulators if needed. Finish Xcode first launch and
verify the selected developer directory. The release metadata tool needs a
Python with `hashlib.file_digest` (3.11 or later).

The provisional deployment target is **iPadOS 15.0**. Both the pinned Flutter
runner template and the installed Xcode SDK's supported deployment range
start at 15.0. Flutter and the built Objective-C native asset target 15.0.
The Swift plugins support 13.0 and the SQLite device and simulator binaries
target 12.0 and 14.0 respectively. No Milestone 1 API raises the minimum.
The PDF host requires iPadOS 26.2 for a JavaScript API in the pinned PDF.js.
The oldest actual reader run was on 26.7.3. Execution on 15.0 and 26.2
remains unverified.

The original generation command was run in a disposable directory containing
copies of the current `.metadata` and `pubspec.yaml`.

```sh
flutter create --platforms=ios --org io.busystack --project-name busybooks --no-pub .
```

Keep the generated iOS tree and platform metadata. Review future template
diffs in isolation. The [pinned template](https://github.com/flutter/flutter/tree/fd84ba6db81a704a5cc59ea539c3ecc244c930b3/packages/flutter_tools/templates/app/ios.tmpl)
uses Swift, a Flutter scene delegate and implicit-engine plugin registration
in `AppDelegate.swift`. Flutter generates the Swift Package Manager integration,
plugin registrant and build settings. Keep local paths, generated packages and
personal signing settings out of source control.

The workspace and scheme remain Runner. The product is BusyBooks,
`io.busystack.busybooks`, with `TARGETED_DEVICE_FAMILY = 2` in each configuration.
Xcode derives `UIDeviceFamily`. All four iPad orientations and one resizable
scene are enabled. The version and build come from `pubspec.yaml` via
`FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` (0.1.3+1). Use a positive
integer suffix for subsequent Apple builds. The asset catalog uses the
BusyBooks logo on opaque white, a single 1024 px app icon, and 128 pt launch
art at 1×, 2× and 3×. The source artwork lives under `assets/branding/`.

## Build and run

Run in the project root with the pinned Flutter bin directory on PATH.

```sh
flutter doctor -v
xcodebuild -version
xcode-select -p
xcrun simctl list runtimes
xcrun simctl list devices available
python3 tools/release_metadata.py --toolchain --flutter-bin "$(command -v flutter)"
flutter pub get --enforce-lockfile
flutter gen-l10n
flutter pub deps
flutter build ios --simulator --debug --no-pub
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Debug -sdk iphonesimulator -showBuildSettings
```

Set `IPAD` to the UDID of a disposable iPad simulator. Boot it if stopped.

```sh
xcrun simctl bootstatus "$IPAD" -b
open -a Simulator
flutter devices
flutter run -d "$IPAD" --debug --no-pub
```

After detaching, run the hosted Swift configuration test with the debug
simulator settings in place, then build the unsigned hardware application.

```sh
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination "platform=iOS Simulator,id=$IPAD" \
  test -only-testing:RunnerTests
flutter build ios --release --no-codesign --no-pub
for platform in iphonesimulator iphoneos; do
  app="build/ios/$platform/BusyBooks.app"
  plutil -p "$app/Info.plist"
  file "$app/BusyBooks"
  xcrun vtool -show-build "$app/Frameworks/sqlite3.framework/sqlite3"
  xcrun dwarfdump --uuid "$app/Frameworks/sqlite3.framework/sqlite3"
  nm -gU "$app/Frameworks/sqlite3.framework/sqlite3" | grep _sqlite3_open_v2
done
```

## Local development signing

Pair and unlock a development iPad, enable Developer Mode and sign in to
Xcode. Select the authorized Personal Team in Xcode's account settings.
Use the team ID associated with its Apple Development certificate. Set
`DEVICE_ID` to the physical iPad's UDID from `flutter devices`.

Create `ios/Runner.xcodeproj/xcuserdata/Development.xcconfig` locally.
The existing iOS ignore rules cover this directory. Replace the placeholder
with the local team ID. The override selects the development identifier for
Runner on hardware. Other targets inherit their own identifiers, including
Swift package resource bundles.

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_STYLE = Automatic
BUSYBOOKS_ID_Runner = io.busystack.busybooks.dev
PRODUCT_BUNDLE_IDENTIFIER[sdk=iphoneos*] = $(BUSYBOOKS_ID_$(TARGET_NAME):default=$(inherited))
```

The following command sequence builds the release configuration with a
development signature so the app can start independently of a debugger.
Xcode manages the development profile and device registration.

```sh
local_config=ios/Runner.xcodeproj/xcuserdata/Development.xcconfig
app=build/ipad-development/Build/Products/Release-iphoneos/BusyBooks.app
git check-ignore "$local_config" &&
flutter pub get --enforce-lockfile &&
flutter build ios --release --no-codesign --config-only --no-pub &&
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination "platform=iOS,id=$DEVICE_ID" \
  -xcconfig "$local_config" -derivedDataPath "$PWD/build/ipad-development" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build &&
codesign --verify --deep --strict --verbose=2 "$app" &&
bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist") &&
test "$bundle_id" = io.busystack.busybooks.dev &&
xcrun devicectl device install app --device "$DEVICE_ID" "$app" &&
xcrun devicectl device process launch --device "$DEVICE_ID" "$bundle_id"
```

Approve any Apple security prompts locally. For a first launch blocked
by developer trust, verify the signing identity and device profile. On
the iPad open Settings → General → VPN & Device Management and approve
the matching developer under Developer App, then launch again. Check the
expiration of the embedded profile and repeat the signed build and
installation when it expires. Keeping the same identifier lets the
development app reuse its sandbox. Builds without the local override
use `io.busystack.busybooks`. Corporate provisioning remains unverified.
See Apple's [Personal Team guidance](https://developer.apple.com/help/account/basics/about-your-developer-account)
and [Device Hub instructions](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub).

## Application boundary

- `app_platform.dart` distinguishes the iPad shell from desktop hosts.
  `main.dart` initializes native windows only on Linux and Windows. The iPad
  shell uses safe areas and leaves room for floating window controls.
  Flutter popup menus and selection controls work without GTK or Win32.
- The existing Riverpod providers, router, workspace, settings store and
  localization remain shared. The iPad command registry admits supported
  actions only. The implicit engine registers the native reader factory.
  Home creates no web view. The reading route accepts a SHA-256 identity.
  The iPad registry handles Command shortcuts and reader events. Desktop
  window forwarding, file drops, appearance listeners and speech stay off.
  General settings use Flutter's system brightness and accessibility data.
- Settings writes start on change. A single lifecycle listener flushes
  pending work on inactivity. Resume retains the worker and its profile
  lock. No final close callback is required for committed changes. Startup
  failure releases acquired resources before retry. The error screen
  serializes retries and never tries to close an iPad window.

## Private storage and native code

The main isolate resolves Application Support via `path_provider` 2.1.6
and `path_provider_foundation` 2.6.0 (Dart FFI through `objective_c` 9.5.0).
The worker receives a path. iOS ignores `BUSYBOOKS_PROFILE`. Use disposable
simulators for separate profiles. Desktop absolute overrides still work.

- `settings.json` retains the existing schema. `AtomicFileWriter` flushes
  complete bytes to a private staging directory under the target parent,
  checks the target type, then uses the same-filesystem Darwin rename.
  A failed publication leaves the previous file in place. Cleanup runs
  on exit. A damaged input is preserved as `settings.json.damaged-*`
  before replacement. Exclusive publication and validated external file
  exchange remain unsupported on Darwin.
- `reading-data.sqlite` and `.reading-data-lock` retain the established
  [worker, transactions, migrations and profile lock](storage.md).
  Collection operations use database records. Private publication preparation
  uses Darwin file identity and free-space checks. The regenerable cache is
  excluded from backup. User data retains the default backup policy.
- The locked `sqlite3` 3.7.0 build hook selects its upstream native asset
  for each Apple target. Linux keeps `source.linux: system`. Check the
  downloaded library against the locked package's asset hashes and compare
  its UUID with the packaged framework. On Apple silicon the arm64 simulator
  library must report IOSSIMULATOR and the device library IOS.
- SwiftPM registers `file_selector_ios` 0.5.3+6 and `url_launcher_ios` 6.4.2.
  BusyBooks presents its own open-in-place picker. No desktop window
  plugin is registered. The privacy manifest declares C617.1 for timestamps
  in the app container, 3B52.1 for user-authorized documents and E174.1
  for checking space before preparing publications. It declares no tracking or collected data.
  Flutter and the plugins supply their own manifests. No file sharing,
  background modes, extra entitlements, iCloud or transport exceptions
  are needed. Revisit declarations before enabling new features.

## Regression checks

```sh
dart format --output=none --set-exit-if-changed lib test tools
python3 tools/check_analysis.py "$(command -v dart)"
flutter test --no-pub test/src/ipados_test.dart test/src/document_access_test.dart
flutter test --no-pub
```

The iPad suite uses real temporary profiles, SQLite and failure injection.
Desktop file identity and publication tests require Linux or Windows.
Keep the [desktop qualification procedures](releases.md) intact.

On a standard and a large iPad, verify fresh Home, Settings, a theme change,
collection creation with the software keyboard, navigation via Home and Open
Collection, rename, rotation and floating window resizing. Check Recent and
the sidebar at minimum width. Exercise unsupported shortcuts and inspect the
menus. Background and resume repeatedly. Terminate and relaunch several times
to verify the theme, collection and Recent. Save screenshots and logs under
ignored `evidence/ipados/`.

```sh
mkdir -p evidence/ipados
xcrun simctl io "$IPAD" screenshot evidence/ipados/home.png
xcrun simctl terminate "$IPAD" io.busystack.busybooks
data="$(xcrun simctl get_app_container "$IPAD" io.busystack.busybooks data)"
support="$data/Library/Application Support"
sqlite3 -readonly "$support/reading-data.sqlite" 'PRAGMA integrity_check; PRAGMA foreign_key_check;'
xcrun simctl launch "$IPAD" io.busystack.busybooks
```

To exercise Retry, stop the app on a disposable simulator and hold an exclusive
POSIX record lock on its existing `.reading-data-lock` from the Mac. Launch,
verify the diagnostic, release the lock and tap **Retry**. Check that the
original data returns. For damaged settings, save a copy with the app stopped,
substitute malformed JSON on the disposable simulator, launch, dismiss the
warning, and save a theme. Verify the damaged copy and the new JSON.
Inspect the console for plugin, SQLite, loader, layout and lifecycle errors.

## Physical qualification

On 2026-12-29, the development-signed arm64 Release build of 0.1.3+1
from `38454a5` passed M1-01 through M1-18 on an 11-inch iPad Pro
running iPadOS 26.7.3 (23H131). The test used a fresh
`io.busystack.busybooks.dev` container. The app retained the active
collection across three background cycles. Four cold starts confirmed
the renamed collection and Dark appearance. Rotation covered 834 × 1194
and 1194 × 834 points. A 375 × 486 window supported Recent, navigation
and input by tapping the software keyboard.

For the startup test, the app was stopped and its disposable profile
backed up with the SQLite WAL. Two checkpointed copies preserved every
row. One had a newer schema version. The app rejected it and showed
Retry. After the valid copy was restored, Retry reopened the renamed
collection in the same process. SQLite integrity and foreign key checks
passed. Never substitute a database in a user's profile.

The local report, screenshots, build identity and test logs are under
`evidence/ipados/device/` on the qualification Mac. Keep device captures,
profiles, Xcode result bundles and personal identifiers out of Git.

## Technical references

- Flutter [iOS setup](https://docs.flutter.dev/platform-integration/ios/setup),
  [deployment](https://docs.flutter.dev/deployment/ios),
  [UIScene adoption](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate),
  [SwiftPM](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers),
  [lifecycle](https://api.flutter.dev/flutter/widgets/AppLifecycleListener-class.html)
  and [isolates](https://docs.flutter.dev/perf/isolates).
- Apple [build settings](https://developer.apple.com/documentation/xcode/build-settings-reference),
  [resizable windows](https://developer.apple.com/documentation/technotes/tn3192-Migrating-your-app-from-the-deprecated-UIRequiresFullScreen-key),
  [Application Support](https://developer.apple.com/documentation/foundation/filemanager/searchpathdirectory/applicationsupportdirectory),
  [required reasons](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
  and [signing](https://developer.apple.com/support/code-signing/).
- Dart [Darwin file operations](https://github.com/dart-lang/sdk/blob/3.14.4/runtime/bin/file_macos.cc),
  [native interop](https://dart.dev/interop/c-interop) and
  [sqlite3 3.7.0](https://pub.dev/packages/sqlite3/versions/3.7.0), including
  `doc/hook.md` in the resolved package.
