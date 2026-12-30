# iPadOS reader qualification

## Milestone 4 interaction boundary

Use the [shared workspace](reading-workspace.md) in the normal application
for touch qualification. The isolated reader target below cannot exercise
the app's menus, notes, persistence or sidebar. The production Flutter
view hosts one WKWebView. Viewport and session acknowledgements continue
to govern when native pixels can be shown. Search and contextual notes
do not create additional browser instances.

WebKit presents its own selection controls. The app uses a separate,
fixed-height strip outside the document and observes DOM selection changes.
The [WKUIDelegate](https://developer.apple.com/documentation/webkit/wkuidelegate)
edit-menu callbacks are lifecycle notifications. BusyBooks does not replace
WebKit's interaction delegate, inspect private views or rewrite vendor code.
The app's own overlay routes coexist with the platform view using Flutter's
[gesture recognizer contract](https://api.flutter.dev/flutter/widgets/UiKitView/gestureRecognizers.html).
The region adapter uses [pointer capture and cancellation](https://www.w3.org/TR/pointerevents/).
Note bodies remain in the Flutter and SQLite layers.

Check both narrow sheets and anchored presentations against Apple's
[popover](https://developer.apple.com/design/human-interface-guidelines/popovers)
and [sidebar](https://developer.apple.com/design/human-interface-guidelines/sidebars)
guidance. Follow the [Flutter accessibility checks](https://docs.flutter.dev/ui/accessibility/accessibility-testing)
with VoiceOver and Accessibility Inspector on the actual publication.

## Earlier engine qualification

On 2026-12-29 BusyBooks 0.1.3+1 rendered the 14 non-CBR fixtures on an
11-inch iPad Pro (iPadOS 26.7.3, 23H131), iPad A16 and 13-inch iPad Pro
M5 simulators (27.3, 24C64). The physical build used the Release configuration,
ARM64 and a development signature. A final pass used the original packaged
bootstrap without the DOM observation script. The normal app continues to
open Home. Only a separate test entry point can open the private fixture set.

## Resource origin and platform boundary

The first experiment ran the same WebKit test on a custom scheme and on an
ephemeral IPv4 loopback origin. Both worked on all three targets. Both reported
a secure context, the expected SHA-256 digest, module imports, local fetches,
MIME types, a laid-out blob iframe, PDF.js worker readiness, streaming WASM
compilation, WASM execution, canvas pixels, ResizeObserver, a DOM range and
selection, and native message delivery. This is empirical evidence for the
tested WebKit versions. Test [secure context behavior](https://developer.mozilla.org/en-US/docs/Web/Security/Secure_Contexts)
and [digest](https://developer.mozilla.org/en-US/docs/Web/API/SubtleCrypto/digest)
again on any older runtime.

The production runner uses [WKURLSchemeHandler](https://developer.apple.com/documentation/webkit/wkurlschemehandler).
There is no listening socket, network entitlement or ATS exception. The
loopback comparison lives only in the capability probe.

- The implicit engine registers a [Flutter platform view](https://docs.flutter.dev/platform-integration/ios/platform-views)
  and the existing `io.busystack.busybooks/reader` channel. Flutter's
  `NativeReaderSurface` owns layout. UIKit hosts the web view and receives
  gestures directly. Bounds acknowledge actual UIKit size before reveal.
  The existing modal lease covers the reader with its snapshot, then restores
  visibility and focus. Desktop geometry stays in its own runners.
- `ReaderHost.swift` creates a fresh WKWebView, [nonpersistent store](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent()),
  random origin and inventory per open. The main page is the existing
  `index_linux.html` because it specifies the custom-scheme CSP. Only its
  initial main-frame navigation is allowed. Blob frames and blank frame
  initialization are permitted. New windows, downloads, link previews and
  external navigation are denied. A [content rule list](https://developer.apple.com/documentation/webkit/wkcontentruleliststore)
  also blocks network and file URLs. Rule compilation fails closed.
- A weak [script message handler](https://developer.apple.com/documentation/webkit/wkscriptmessagehandler)
  checks the active view, main frame, [origin and document](https://developer.apple.com/documentation/webkit/wkframeinfo),
  session and 1 MiB envelope. Commands use named JavaScript arguments.
  The Dart transport and adapter retain ordering, multi-frame assembly,
  cancellation, session invalidation and explicit renderer acknowledgements.
  Each close detaches the handler, invalidates outstanding requests and
  removes the view. [Content process termination](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate(_:))
  reports a reader error. Retry revalidates the original with a new session.
- `ReaderResources.swift` accepts GETs only for its own origin. It serves
  MIME-typed reader assets, the verified index and entries named by the
  sealed inventory, or the verified PDF. The handler checks index version,
  book ID, format, sizes, logical-name hashes and resource digests. The
  existing JavaScript integrity and sanitization checks remain in place.
  PDF reads verify the snapshot and stream the same open file in 256 KiB
  chunks. [Scheme task](https://developer.apple.com/documentation/webkit/wkurlschemetask)
  callbacks recheck cancellation on the main queue. PDF scripting and XFA
  remain disabled.

## Darwin storage

The existing worker owns SQLite, validation, cache staging and publication.
No new schema, plugin calls in the worker or alternate preparation path are
required. `PublicationFiles.m` uses SDK structures for `lstat` and `statfs`
behind a small [Dart FFI](https://dart.dev/interop/c-interop) boundary.
Device and inode identify an instance. SHA-256 still identifies the book.
The bridge verifies private paths and physical types, checks available
blocks with overflow protection and excludes the regenerable cache from
backup. The [privacy manifest](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)
covers local timestamps and disk-space preflight.

The first hardware run rejected absolute paths with ELOOP. A system ancestor
such as /var can be a symlink. The handler now opens the trusted app container
and uses `openat` with `O_NOFOLLOW_ANY` below it. Native tests cover corrupt
bytes and seals, unlisted resources, symlinks, PDF replacement and cancelled
reads. These capabilities cover private files only.

## Formats and minimum OS

| Input | Verified behavior |
| --- | --- |
| EPUB 2 | NCX, DTBook fixture and representative KEPUB rendered. Navigation reached the second section and reopened its CFI. |
| EPUB 3 | Reflow and fixed layout rendered. Next, CFI restoration, selection and sepia changes worked. |
| PDF | Text layer, selection rectangles, image-only page, next page, 1.5 zoom and PDF point restoration worked. |
| FB2 | UTF-8, UTF-16, Windows-1251, FBZ and FB2.ZIP rendered and navigated. |
| CBZ | Both stored and deflated page sets rendered and navigated. |
| CBR | Rejected before desktop process creation. |

The application deployment target remains **15.0** for Home, settings and
collections. The **oldest actual reader run was 26.7.3**. The native PDF
entry point requires at least 26.2. The pinned PDF.js uses
`Map.prototype.getOrInsertComputed` in the render path. [Browser compatibility data](https://github.com/mdn/browser-compat-data/blob/main/javascript/builtins/Map.json)
places that API at Safari 26.2. The worker also uses
[Uint8Array.toHex](https://webkit.org/blog/16301/webkit-features-in-safari-18-2/).
Treat 26.2 as a necessary PDF API floor. No runtime between 15.0 and 26.7.3
was available for qualification. Do not advertise the full reader on 15.0.

The 27.3 simulator supported async iteration on ReadableStream. Physical
26.7.3 supported `getReader()` but lacked `Symbol.asyncIterator` on the stream.
PDF.js 5.5.207's `PDFPageProxy.getTextContent` failed in its for-await loop.
BusyBooks now uses the public `streamTextContent()` API on that WebKit,
collecting ordered items, language and style records for both rendering
and search. Engines with async iteration continue using `getTextContent()`.
The PDF.js and Foliate.js pins and sources are unchanged. See
[reader provenance](readers.md#dependency-provenance).

## Reproducing the checks

Start from a tracked checkout with the [pinned toolchain and signing setup](ipados.md).
Set IPAD to a booted disposable simulator UDID. Repeat with the other size.
Use separate empty export paths for each mode. The staging tool copies tracked
files only, including current edits. Keep the signing file in the original checkout.

```sh
repo=$PWD
work=$(mktemp -d)
mode=observations
python3 tools/ipados/stage.py "$mode" "$work/app"
cd "$work/app"
flutter pub get --enforce-lockfile
flutter gen-l10n
target=tools/ipados/reader_probe.dart
if [ "$mode" = compatibility ]; then target=lib/main.dart; fi
flutter build ios --simulator --debug --no-pub -t "$target"
bundle=io.busystack.busybooks
xcrun simctl install "$IPAD" build/ios/iphonesimulator/BusyBooks.app
data=$(xcrun simctl get_app_container "$IPAD" "$bundle" data)
root="$data/Library/Caches/BusyBooks-M2"
mkdir -p "$root"
if [ "$mode" != compatibility ]; then ditto fixtures "$root/fixtures"; fi
xcrun simctl launch --terminate-running-process "$IPAD" "$bundle"
```

Run `compatibility` first. Inspect `Library/Caches/wk-busybooks.json` and
`wk-http.json`. Every capability must be true. The `observations` export adds
a first-party observer to the disposable bootstrap. It examines actual DOM
ranges, canvases and selection events, requests forbidden resources and
records CSP violations. The `reader` export exercises the same host with the
unaltered production bootstrap. The test target mounts the shared controller,
workspace and platform view. It opens the normal database worker on a separate
profile beneath `Library/Caches/BusyBooks-M2`.

For hardware, build the export and point Xcode at the original ignored
development settings. Use the paired DEVICE_ID. Never uninstall the app to
switch targets. Installation preserves the main app's data.

```sh
flutter build ios --release --no-codesign --config-only --no-pub -t "$target"
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination "platform=iOS,id=$DEVICE_ID" \
  -xcconfig "$repo/ios/Runner.xcodeproj/xcuserdata/Development.xcconfig" \
  -derivedDataPath "$work/dd" -allowProvisioningUpdates build
app="$work/dd/Build/Products/Release-iphoneos/BusyBooks.app"
bundle=io.busystack.busybooks.dev
codesign --verify --deep --strict "$app" &&
  test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "$bundle" &&
  xcrun devicectl device install app --device "$DEVICE_ID" "$app"
root=Library/Caches/BusyBooks-M2
if [ "$mode" != compatibility ]; then
  xcrun devicectl device copy to --device "$DEVICE_ID" \
    --domain-type appDataContainer --domain-identifier "$bundle" \
    --source fixtures --destination "$root/fixtures"
fi
xcrun devicectl device process launch --terminate-existing --device "$DEVICE_ID" "$bundle"
```

After completion, copy the reader's `report` directory with
`xcrun devicectl device copy from`, the same domain flags,
`--source "$root/report"` and a new local `--destination`. Logs are append-only.
Inspect events following the latest launch. Require the expected opens,
screenshots, anchor changes or end positions, complete and closed events,
and a final done. Investigate every exception, Flutter error or missing result.
For a cold launch compare stored with the first settled anchor in identical
geometry. A held book waits instead of emitting done.

An optional `plan.json` beside `fixtures` in the test cache selects only
allowlisted fixtures. Relaunch with the same directory for each plan.

```json
{
  "names": ["reflowable.epub", "text.pdf", "damaged.pdf", "protected.epub",
            "formats/comic-corrupt.cbz", "formats/comic-rar4-stored.cbr"],
  "transport": true, "switch": true, "appearance": true
}
```

Expect rejection of the last four, obsolete and oversized commands,
a completed multi-frame transfer, modal coverage and successful reveal.
Use `{"names":["long.pdf"],"hold":true,"retry":true}` for touch, rotation,
window resizing, background/resume and termination. Repeat with long.epub.
In the isolated run identify the newly created, dedicated WebContent process
before terminating it. Never target an unidentified system or shared process.
The probe invokes the real Retry controller after the failure. Check the
recovered position, snapshot and close. For stress, repeat the three names
long.epub, long.pdf and formats/comic-long.cbz eight times in the names
array with capture false. Record app and dedicated WebContent footprints
separately in Instruments Activity Monitor and review the device crash index.
Reinstall the normal signed build from the original checkout afterwards.

Run the standard [regressions](ipados.md#regression-checks),
`python3 tools/verify_vendor.py`, `node tools/reader_logic_probe.mjs` and
`xcodebuild test` for the Runner scheme on a disposable simulator.
Keep screenshots, JSONL, profiling data and build identities local under
`evidence/ipados/milestone2/`. The 24-cycle device run peaked at 91 MiB
of sampled app footprint. The separate long-PDF WebContent sample reached
421.52 MiB during interaction. No matching crash or jetsam report appeared.
This short run does not establish a sustained memory ceiling.

## CBR decision and Files integration

The 48 Unix RARDLL objects from [the pinned UnRAR 7.21 source](unrar-provenance.md)
compiled and linked as an ARM64 iOS library with the 27.3 SDK targeting 15.0.
The link exposed the archive, header, process-file and callback APIs. No decoder
was shipped, signed into the app or qualified for execution. The desktop
worker relies on a killable process with independent memory and time limits.
An in-process wrapper would share the app's crash and allocation budget.
A callback cannot guarantee that a solid decoder stops during a long operation.

Keep CBR off until a separately reviewed design proves bounded memory, reliable
cancellation and cleanup, RAR4/5 and solid traversal, CRC verification, link and
path rejection, numeric staging and the existing encryption and volume policy.
Preserve the RAR-only license restrictions and notices. Review the
[distribution rules](https://developer.apple.com/app-store/review/guidelines/)
before packaging any new native code.

[Files integration](ipados-files.md) supplies the production route, document
authorization and handoff to the same worker. The private fixture target
remains isolated. Keep external writes, speech and system font discovery
gated until their own qualification. Recheck older
WebKit runtimes and memory on longer real-world books before shipping.
