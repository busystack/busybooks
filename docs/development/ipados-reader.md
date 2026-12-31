# iPadOS reader qualification

## Reading workspace

Use the [shared workspace](reading-workspace.md) in the normal application
for touch qualification. The isolated reader target below cannot exercise
the app's menus, notes, persistence or sidebar. The production Flutter
view hosts one WKWebView. Viewport and session acknowledgements continue
to govern when native pixels can be shown. Search and contextual notes
do not create additional browser instances.

WebKit presents its own selection controls. The app uses a separate,
fixed-height strip outside the document and observes DOM selection changes.
During a manual selection the paginated EPUB adapter intercepts touch
movement and release in the capture phase. It leaves WebKit's default
selection behavior intact and keeps the paginator out of a handle drag.
Programmatic ranges leave ordinary page swipes available.

Some WebKit iframe drags deliver a touch start and a compatibility mouse
click at the handle without changing the range. The adapter recognizes
that specific mouse event by its coordinates. For a horizontal text range,
a passive UIKit observer reports the displacement on release. It never
recognizes a gesture, cancels touches or delays delivery. A single-use
request links the release to the touched endpoint. Only an unchanged
manual range in the same document, session and viewport can use the
[caret at the destination](https://developer.mozilla.org/en-US/docs/Web/API/Document/caretPositionFromPoint).
WebKit retains its handles and menu. Native endpoint changes take priority.
Multiple touches and cancellation invalidate the request.

The [WKUIDelegate](https://developer.apple.com/documentation/webkit/wkuidelegate)
edit-menu callbacks are lifecycle notifications. BusyBooks does not replace
WebKit's interaction delegate, inspect private views or rewrite vendor code.
The app's own overlay routes coexist with the platform view using Flutter's
[gesture recognizer contract](https://api.flutter.dev/flutter/widgets/UiKitView/gestureRecognizers.html).
The region adapter uses [pointer capture and cancellation](https://www.w3.org/TR/pointerevents/).
The document container can become first responder only during region
review. Its [key commands](https://developer.apple.com/documentation/uikit/uikeycommand)
are scoped to that preview and session. Keys delivered to Flutter or the
document use the same request and validator. When the user adjusts a
valid preview with the keyboard, Save receives focus without scrolling.
Return confirms only a valid, edited preview. Dismissal, replacement or a
hidden surface revokes the native commands.

When Flutter leaves a reader shortcut unhandled, the app delegate can
receive ⌘F or ⇧⌘R through the UIKit responder chain. This covers the first
keypress when Flutter has yet to record the modifier keys. The command
carries the original reader session. The native host rechecks ownership,
visibility, geometry and first responder before forwarding it. Flutter
checks the session again, respects text input and modal focus, then
resolves the binding through the command registry. WebKit keeps its own
focused document keys. Do not dispatch a second copy from a press observer.

Note bodies remain in the Flutter and SQLite layers. Reapplying an iPad
swatch to an identical passage in the current book patches its color. An
equal quotation at another anchor remains independent.

For outline and history jumps, Foliate can replace an iframe before its
successor has loaded. The first-party adapter uses a feature-detected
[view transition](https://developer.mozilla.org/en-US/docs/Web/API/Document/startViewTransition)
to hold the previous chapter without a crossfade. A session, renderer or
selection revision change invalidates a pending update. Skipping a capture
must never repeat the navigation. Check the frame sequence around both the
chapter change and Return to Previous Passage, including the interval before
the footer updates. Compare the rendered publication separately from the
sidebar and location label.

Check both narrow sheets and anchored presentations against Apple's
[popover](https://developer.apple.com/design/human-interface-guidelines/popovers)
and [sidebar](https://developer.apple.com/design/human-interface-guidelines/sidebars)
guidance. Follow the [Flutter accessibility checks](https://docs.flutter.dev/ui/accessibility/accessibility-testing)
with VoiceOver and Accessibility Inspector on the actual publication.

### Links inside highlights

The publication and footnote link handlers own taps on anchors, including
their child elements. The iPad annotation handler checks the target before
opening a note. A highlighted link still has an annotation marker and a
sidebar entry. Painted SVG rectangles are decorative. Keep the underlying
text, links and marker buttons available to assistive technologies. Use the
[standalone UI tests](../../tools/README.md#ipad-reader-qualification) to
compare annotated and unmarked chapters.

## Resource origin and platform boundary

When qualifying a runtime, check module imports, local resources, MIME
types, blob frames, PDF.js workers, streaming WASM, canvas, ResizeObserver,
selection, message delivery, [secure context behavior](https://developer.mozilla.org/en-US/docs/Web/Security/Secure_Contexts)
and [digest](https://developer.mozilla.org/en-US/docs/Web/API/SubtleCrypto/digest).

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

A system ancestor
such as /var can be a symlink. The handler opens the trusted app container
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

The application deployment target is **iPadOS 26.7.3** for all formats. The pinned PDF.js uses
`Map.prototype.getOrInsertComputed` in the render path. [Browser compatibility data](https://github.com/mdn/browser-compat-data/blob/main/javascript/builtins/Map.json)
places that API at Safari 26.2. The worker also uses
[Uint8Array.toHex](https://webkit.org/blog/16301/webkit-features-in-safari-18-2/).
The compatibility probe checks these APIs explicitly. Also open an actual
text PDF and image-only PDF via Files when qualifying a runtime.

The iPadOS 26.2 release simulator (23C54) showed repeated WebContent crashes
in JavaScriptCore during the isolated capability probe and when opening EPUB
and PDF in the normal application. One EPUB replay rendered correctly. Use
26.7.3 as the launch floor based on its physical qualification and the
27.3 simulator coverage.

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
Keep screenshots, logs, traces and build identities outside the checkout.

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
remains isolated. See the [foreground speech](ipados.md#foreground-read-aloud)
and [installed font](typography.md#discovery-resolution-and-preview) integration. Recheck older
WebKit runtimes and memory on longer real-world books before shipping.
