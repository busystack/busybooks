# Development tools

Run tools from the repository root with Flutter 3.50.4 (stable), its bundled
Dart 3.14.4, and the checked-in lockfile. To verify the selected SDK, run
`python3 tools/release_metadata.py --toolchain`.
The desktop CI commands are in [desktop.yml](../.github/workflows/desktop.yml).
Both desktop checks use `python3 tools/check_analysis.py /path/to/dart` to
reject new diagnostics while the pinned SDK's Material migration is pending.
Run `flutter test test/src/reader test/src/reader_workspace_test.dart` for
reader behavior or select a single suite, such as `test/src/reader/lifecycle_test.dart`.
Include `test/src/reading_state_consistency_test.dart` to exercise collection
edits during a switch, failed availability checks and Recents with real SQLite
profiles. The reader tests simulate renderer messages and native failures.
Run `node tools/reader_logic_probe.mjs` to check the sending side of publication
shortcuts, including Ctrl+Home.
The [release procedure](../docs/development/releases.md) documents candidate and
final artifacts, the required main ruleset and installed-package acceptance.
`qualify_linux.sh` preserves the full Linux verification entry;
`qualify_windows.ps1` records the full Windows verification. Packaging validates
the verified outputs rather than treating compilation as release acceptance.
Keep local logs, reports, screenshots and traces outside the checkout. Set
`BUSYBOOKS_QUALIFICATION_DIR` to override `~/busystack-qualification/busybooks`.
Linux verification and Snap and standalone packaging select a subdirectory
there. The Windows helpers also accept the existing explicit evidence directory
in the verification script. Use a fresh location per run. Hosted packaging
passes receipts between steps in the disposable build tree. Run
`python3 tools/qualification_output.py --check` to audit the Git index.

## iPad reader qualification

The standalone XCTest project has no dependency in Runner. Build, sign and
install the [normal app](../docs/development/ipados.md#build-and-run). Use
an isolated profile containing only the [disposable Files set](../docs/development/ipados-files.md#repeating-qualification).
Create **BB3 Alpine** with EPUB Two and A Quiet PDF Library, open the long
PDF and comic from Files so they appear in Recent, and save a highlight
on “chapter” with a note. Begin the long PDF on physical page 1 in single
page mode. Set English, enable the software keyboard and start full screen
in landscape. The UI tests modify only this test data. Run the same named
tests in each build. Some actions require resetting the initial page or panel.

```sh
out="${BUSYBOOKS_QUALIFICATION_DIR:-$HOME/busystack-qualification/busybooks}/ipados/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
DEVICE_ID="$DEVICE" tools/ipados/run_ui.sh "$out/physical" testThumbnails testDistantThumbnails testLayout
DEVICE_ID="$DEVICE" tools/ipados/run_ui.sh "$out/files" testFormats testResumeOriginal
SIMULATOR_ID="$IPAD" tools/ipados/run_ui.sh "$out/simulator" testSearch testAppearance
python3 tools/ipados/profile_stage.py "$out/profile-source"
```

For `testExternalConsent`, run `python3 tools/ipados/consent_fixture.py "$out/fixtures"`
and put the resulting BB3-consent.epub in the disposable BB3-Tests folder.
This variant adds a single example.org link to EPUB Two. The test checks the
URL in the confirmation and cancels without opening an external site.

For `testFormats`, check the reported reading location and the enabled
More Actions button for each original. The navigation arrows alone can be
visible while Files is still opening it. `testResumeOriginal` uses the long
PDF, starting within its first ten physical pages. It backgrounds on page 2,
returns to page 1 and checks the saved location after a cold launch.
`testSearch` verifies the spacing between headings and paragraphs in both
chapter excerpts after cancelling a superseded query.

Use `testReadAloudLifecycle` for playback controls, voices and scene
deactivation, and `testInstalledFontChooser` for installed font search and
preview. The simulator variant also applies Georgia to the disposable EPUB.
The Files cancellation tests keep their output private. For the simulator
portability checks, create a backup on Linux with a collection named
**Portable Linux**, place it in BB3-Tests as `BB3-portable.busybooks`, and
run `testReadingDataPortability` before `testBackupDestinationConflict`.
Copy the resulting archive back to a separate Linux profile and restore it.
Run `testCancelPortableRestoreAtConfirmation` separately to exercise the
confirmation dialog without restoring again.

The UI runner keeps the build directory, log, result bundle and exported
attachments together. The PDF check reads the physical page footer, selected
thumbnail and visible heading via Vision after cropping out the sidebar.
The longer jump starts on physical page 1, scrolls to publisher page 30
(physical page 16), verifies the selection after relaunch and restores page 1.
Use `testPDFOptions` to wait for the rendered page dimensions after zoom,
rotation and fit changes. In landscape with the standard blue selection tint,
`testSelectionHandles` locates both native handles in the rendered EPUB Two
sentence, drags each endpoint and checks the resulting search query and
stationary page. Repeat by hand. Custom display tints, wrapped lines and
alternate fonts can invalidate the locator.

`testAccess` and `testAccessControl` audit the marked and unmarked EPUB
fixture. Each opens the native backlink and returns to the previous passage.
The audit logs the hit-region exception for the separate static period
immediately beside that link. It checks the publication subtree, glyph label
and frame before applying the exception. Findings on actionable controls and
other audit categories still fail. Record VoiceOver traversal separately.

`testSystemCopy` requires the native Copy action after one long press.
`testSelectionMenuRecovery` checks the case where the selection remains
active without the edit menu. It taps the selected word once, checks for
the native menu and verifies the pasted text in Search. It skips when
Copy was already available. Report these outcomes separately.

`testCompactEditor` and `testCompactKeys` use the same 375 × 486 window,
Search field and seven extra lines in the disposable chapter note. The
first types in bulk. The second taps Return and X individually. Disconnect
the hardware keyboard. Check the screenshots and the recorded key frames
in Search, before typing and after settling. UIKit can expose a keyboard
tree when the screen still shows the Dock. Both tests require a hittable
letter, the complete note and full OK and Close targets above the keyboard.
With a note that already contains seven or more line breaks,
`testCompactPaste` copies that note through the system edit menu, appends
it with Paste and checks the exact text and button positions. It then
restores the original note. This exercises the same paste controls a reader
uses with the software keyboard.

Run `testAccess` on EPUB Two and `testAccessControl` on an unmarked copy
of the consent fixture. Both open the first chapter, locate the actual
backlink and record the adjacent period separately. They report all audit
issues. Repeat with VoiceOver. For `testInlineLink`, extend a highlight
through “backlink” in EPUB Two and leave it on print page 17. Relaunching
clears navigation history. Tapping the link must create a return entry
without opening the highlight editor. Returning must consume that entry.

`testFullRotation` expands a floating window if necessary and checks the
publication location, actual screen size and More Actions target in both
orientations. `testSwitchAfterNote` closes the editor directly after a
unique edit, switches to the collection PDF and returns to the EPUB.
Its result establishes where the edit appeared. Use the controlled writer
in the reader tests to establish ordering while a write is pending.

`testReturnInPreview` opens Add Region through the menu to isolate movement
and confirmation from shortcut routing. The keyboard-only cases are
`testKeyboardIllustration`, `testKeyboardFixed`, `testKeyboardComic` and
`testKeyboardPDF`. Wait for enabled reading controls before sending the
first chord. Compare the initial, moved and resized outlines, the enabled
state of Save, the confirmation after Return and the saved row.
The cancellation and menu cases send Command-period, which iPadOS can
deliver as logical Escape. Run `testNamedEscape` separately to check XCTest
delivery of the named key. Verify the physical Escape key independently.
`testRegionFocus` sends the same keys to Search and then to the reader.
It checks that plain text remains local, a shortcut cannot open a preview
over the field, and cancelling an edited preview produces no save message.

The profile summary records event intervals overlapping frames longer than
100 ms. Overlap alone cannot establish the cause of a delay.
The Profile helper copies indexed application paths with local edits into
a fresh external directory and checks every instrumentation point. Stage
new sources before copying. Resolve the locked dependencies and regenerate
localizations in the copy. Use the original checkout's local signing override
with the Profile configuration. Run `testInput` or `testSwitching` and retrieve
`Library/Caches/reader-profile.csv` with `devicectl device copy from` before
another launch. Each launch replaces the CSV. `testSwitching` prepares any
missing Recent rows before starting five PDF and comic pairs. Check the
ten timed opens and the return to the initial page after each page turn.
Exclude picker preparation from the timed windows. A commit sample includes
the worker round trip. A transport sample measures dispatch completion. Neither
measures user-perceived input latency. Correlate these with the phase
timestamps, the test log's MEASURE markers and Instruments traces. Reinstall
the normal signed Release before manual checks. No measurement code or
failure injection runs in that app.

Summarize a run with `python3 tools/ipados/profile_summary.py "$out/physical"`.
The distribution reports p95 and maximum for each phase, sampled RSS and
round trips. Windows include XCTest overhead and any explicit waits.
For an optional VM timeline comparison, place a same-process
`getVMTimeline` result or its JSON-RPC envelope in `local-vm.json` beside
the CSV. The summary matches frame numbers to the engine's vsync timestamps
on the same thread. It reports query and edit offsets and the union of
completed platform message intervals before building. A rolling capture
can omit long frames. Gaps in the recorded intervals have no attribution.

To compare input methods, run `testInputComparison` with the English software
keyboard. It enters “chapter” into the note and Search four times in one
process. The outer runs use XCTest text entry and the middle runs tap keys
individually. Compare frame phases and commit counts for each interval.
The different delivery rates affect coalescing and the number of frames.

Start each simulator helper before its runner creates the result path.
Use a fresh output directory and wait for the fixture checks to finish.

```sh
start_guard() {
  guard_log="$out/$2-guard.log"
  python3 "tools/ipados/$1.py" "$IPAD" "$out/$2/run.log" >"$guard_log" 2>&1 &
  guard=$!
  until grep -q '^READY$' "$guard_log" 2>/dev/null; do
    kill -0 "$guard" 2>/dev/null || { cat "$guard_log"; return 1; }
    sleep 0.2
  done
}
```

For failure recovery use a separate simulator profile containing **only**
the noted EPUB Two fixture from Recent. Start the helper in the background
immediately before the UI test. It takes a temporary write reservation and
rolls back without changing records. The app's Retry must commit the first
edit, and Discard must leave exactly that edit after the second failure.

```sh
start_guard hold_write lock || exit 1
SIMULATOR_ID="$IPAD" tools/ipados/run_ui.sh "$out/lock" testWriteLock
wait "$guard"
```

On the same isolated simulator, store the file under On My iPad →
BB3-Tests → BB3-epub2.epub. The helper compares the exact repository bytes,
saves an independent copy, temporarily removes only this fixture, restores
it for Locate Book and checks that the annotation and note survived.

```sh
start_guard missing_original missing || exit 1
SIMULATOR_ID="$IPAD" tools/ipados/run_ui.sh "$out/missing" testMissingOriginal
wait "$guard"
```

If the helper was forcibly stopped while the file was absent, run
`python3 tools/ipados/missing_original.py "$IPAD" "$out/missing/run.log" --restore-only`
with the interrupted run's output directory. It verifies the profile and
backup against the test fixture and refuses to overwrite a replacement.

For WebKit recovery, close other apps on a dedicated simulator. Start the
helper first with a fresh output path. It checks the simulator and BusyBooks
process identities twice and stops if another WebContent process is present.
Verify the Retry screen and previously saved note in the exported images.

```sh
start_guard interrupt_webcontent web || exit 1
SIMULATOR_ID="$IPAD" tools/ipados/run_ui.sh "$out/web" testWebProcess
wait "$guard"
```

On a physical iPad, add a note containing “Été ” to the chapter highlight,
and leave EPUB Two on print page 17. Close any other apps using WebKit.
First run the same sequence without signalling to establish ownership.
The observer requires a single new WebContent process when the reader
opens, its exit when returning Home, and a different process on reopen.
The interruption run checks Retry, page 17, chapter text and exact note
text in the normal signed app.

```sh
run_device_web_check() {
  result="$out/$1"
  method="$2"
  shift 2
  python3 tools/ipados/interrupt_device_webcontent.py "$DEVICE" "$result/run.log" "$@" \
    >"$result-observer.log" 2>&1 &
  guard=$!
  until grep -q '^READY$' "$result-observer.log" 2>/dev/null; do
    kill -0 "$guard" 2>/dev/null || { cat "$result-observer.log"; return 1; }
    sleep 0.2
  done
  DEVICE_ID="$DEVICE" tools/ipados/run_ui.sh "$result" "$method" || {
    kill "$guard" 2>/dev/null || true
    wait "$guard" 2>/dev/null || true
    return 1
  }
  wait "$guard"
}
run_device_web_check web-observation testPhysicalWebContent &&
  run_device_web_check web-interruption testPhysicalWebContentInterruption --interrupt
```

## Core and format checks

| Tool | Purpose |
| --- | --- |
| `storage_probe.dart` | Real SQLite/file workspace and backup boundary scenarios from `test/support` |
| `cache_probe.dart` | Cache identity, path isolation and resource checks |
| `annotation_order_probe.dart` | Semantic publication ordering |
| `move_volume_probe.dart DIR_A DIR_B` | Moves/recovery between two writable locations on different filesystems |
| `format_probe.dart` | Format preparation, original-byte export, locators, cache deletion/restart and data-only backup |
| `format_resources_probe.dart` | Resource ownership and active-decoder cancellation |
| `reader_logic_probe.mjs` | CFI, network policy, geometry and controlled adapter regressions |
| `reader_appearance_probe.mjs` | Production appearance dispatch/CSS, effective page tint, app/System overrides, retained state and selection-preserving PDF layout; included in `reader_logic_probe.mjs` |
| `reader_focus_probe.mjs` | Application focus protocol and resize/selection ownership with fresh controlled interfaces; also imported by `reader_logic_probe.mjs` |
| `pdf_selection_probe.mjs` | Logical PDF endpoint/direction, ownership and cancellation regressions using application-owned DOM fixtures; included in `reader_logic_probe.mjs` |
| `qualify_rar.py DECODER` | Exact decoded RAR4/5 fixture bytes and corrupt/encrypted/multipart/path rejection |
| `check_epub2_fixtures.py EPUBCHECK_JAR` | Independent EPUB 2 schemas and narrowly scoped checker exceptions |

Run Dart tools with `dart run tools/NAME.dart`, Python tools with `python3 tools/NAME.py`, and the JavaScript entry with `node tools/reader_logic_probe.mjs`.
The JavaScript entry imports `fixed_layout_probe.mjs`, `reader_startup_probe.mjs`,
`reader_defects_probe.mjs`, `reader_review_regressions.mjs`,
`reader_sidebar_probe.mjs`, `typography_probe.mjs`, `reader_appearance_probe.mjs`,
`comic_interaction_probe.mjs`, `literal_search_probe.mjs`,
`epub_integration_probe.mjs`, `reader_focus_probe.mjs` and `pdf_selection_probe.mjs`. These execute actual
adapter/renderer logic with controlled APIs; they do not establish native layout,
selection or focus.
The focus probe rejects synthetic input and detached/replaced publication
documents, checks current visible-document ownership, and coalesces resize
updates while preserving the exact source anchor. It checks stale resize rejection,
detached-selection clearing and absence of new selection popovers. It uses
application-owned fixtures; no browser or dependency implementation is replaced.
The defects probe also exercises PDF pause/drain/resume ordering, coalesced hidden
resize, retained source coordinates during hidden flush, expired/stopped passage
requests, and content search when display animation frames are unavailable.

`pdf_selection_native_proof.js` uses actual PDF.js text layers and public DOM APIs
through the existing controlled-resource Chromium runner. Run it with the pinned
Dart on PATH and
`BUSYBOOKS_REVIEW_PROOF="$PWD/tools/pdf_selection_native_proof.js" node tools/probe_chromium_format_review.mjs "$PWD/test/fixtures/text.pdf"`.
It checks exact multi-page endpoints/direction, original source anchors, application
annotation overlays across resize, clear and replacement behavior, hidden resume,
keyboard-link navigation/history, and absence
of focus or popup activation. The controlled defects probe also checks a queued
internal link and failed/stale layout cleanup against actual adapter functions.
Native pane focus/clipboard acceptance still requires the actual desktop apps.

Focused Flutter coverage lives in `book_presentation_test.dart`,
`reader_focus_geometry_test.dart`,
`deferred_reader_navigation_test.dart`,
`book_search_session_test.dart`, `reader_workspace_test.dart`, the behavior suites
under `test/src/reader` and the annotation suites under `test/src`.

Build the application first for the bundled RAR decoder. Set
`BUSYBOOKS_COMIC_DECODER` to its absolute path for Dart format/resource checks;
installed reading uses the sibling helper. EPUBCheck validation additionally
requires Java, `xmllint` and EPUBCheck 5.4.0; the CI workflow pins its download
checksum. See [format fixture provenance](../test/fixtures/formats/PROVENANCE.md).

## iPad reader checks

Use [the iPad verification procedure](../docs/development/ipados-reader.md)
for the executable WebKit probe and the isolated reader target. Run
`python3 tools/ipados/stage.py --help` from a checkout. Staging copies tracked
files into a new directory, leaving the production runner and assets alone.
The reader target shares the non-CBR corpus with `prepare_engine_probe.dart`.
For [Files qualification](../docs/development/ipados-files.md), launch the
normal app. Keep test publications outside its container and use the system
picker. Run the Swift RunnerTests and `test/src/document_access_test.dart`
for the coordination, migration, isolation and recovery cases.

## Native desktop checks

Linux probes require the development/runtime packages listed in
[README](../README.md), plus `g++`, Python and Node for their harnesses. They run
on a desktop display/session bus, or under `xvfb-run -a dbus-run-session --` for
headless CI. Build the Linux release first for bundled decoder/opening checks.

| Entry point | Native boundary and supporting tools |
| --- | --- |
| `bash tools/probe_linux_input.sh` | Actual GTK input/teardown, portable menu contract and view retirement from `test/src/linux_reader_surface_test.cc`, `native_menu_selection_test.cc` and `native_view_retirement_test.cc` |
| `bash tools/probe_linux_engines.sh` | WebKitGTK engine smoke using `prepare_engine_probe.dart` and `native_engine_probe.cc` |
| `bash tools/probe_linux_formats.sh` | Format matrix, typed locator validation and real-store/cache restart using `prepare_format_acceptance.dart`, `formats_native_proof.js` and `validate_native_locations.dart` |
| `bash tools/probe_linux_format_review.sh` | Overflow/spread/region, spine fallback and unnamed FB2 section regressions using `format_review_native_proof.js` and the same preparation/validation helpers |
| `bash tools/probe_linux_format_review.sh --regions` | PDF page, fixed EPUB page, and EPUB/FB2 illustration selection geometry, native activation bounds, resize and storage/cache reopening in the existing WebKitGTK harness |
| `bash tools/probe_review_corrections.sh` | Encoded paths, SVG resources, excerpts, page/flush ordering and missing first-document rejection; generates disposable inputs with `make_review_fixtures.py` and runs `review_native_proof.js` |
| `bash tools/probe_format_hardening.sh` | Actual DOM/frame/EXIF behavior and verified PDF snapshot after source replacement, using `hardening_native_proof.js` |
| `bash tools/probe_linux_typography.sh` | Pango/font preview and actual Foliate glyph/anchor checks using `native_typography_probe.cc`, `prepare_typography_probe.dart`, `make_typography_fixtures.py` and the `typography_*_proof.js` files |
| `python3 tools/probe_linux_mime.py` | Shared MIME registration in disposable XDG directories; optional argument selects the bundle's MIME database |
| `python3 tools/probe_linux_opening.py [BINARY]` | Actual bundle, relative-path forwarding and saved typed locations in SQLite; process termination during cleanup does not establish guarded shutdown |

`probe_chromium_format_review.mjs` runs the same format proof in headless Chrome
through DevTools and accepts optional absolute publication paths. Node must
provide its WebSocket API (use `--experimental-websocket` when required).
`BUSYBOOKS_CHROMIUM_BIN` selects Chrome; `BUSYBOOKS_DART_BIN` selects Dart.
`BUSYBOOKS_REVIEW_PROOF` selects an alternate proof such as
`review_native_proof.js` or `hardening_native_proof.js`.
`theme_native_proof.js` checks the actual computed PDF canvas filter, fixed-page
tint and reflowable document colors across explicit colors, resolved application
overrides and live System changes; comics retain their artwork colors. It uses
the same native/Chromium harness. With the native harness's saved-input JSON
`{"themeSelection":true}`, run only the owned `text.pdf` fixture to additionally
check PDF selection endpoints, source boxes, annotations, deliberate clearing
and absence of a new selection popup across theme updates. Desktop-to-Flutter
brightness propagation, saved preferences and installed-app restart behavior
still require full application acceptance.
`BUSYBOOKS_REVIEW_ANNOTATIONS` supplies saved annotations where applicable.
`BUSYBOOKS_REVIEW_REMOVE_RESOURCE` removes one exact resource-map key only from
the probe's disposable prepared index. Pair it with
`BUSYBOOKS_EXPECT_OPEN_ERROR` to require an opening failure containing the
expected message. This exercises required-document failure without altering an
original publication or third-party implementation.
`probe_chromium_typography.mjs` is the optional Chromium counterpart invoked by
the Linux typography script with generated native font-resolution JSON.
Chromium behavior does not establish WebView2 acceptance.

On Windows, retain the actual `native_font_probe` and `native_menu_probe` CMake
projects and their C++ sources. [Windows development](../docs/development/windows.md)
documents prerequisites, build/run commands and `qualify_windows.ps1`. A native
probe does not substitute for full application acceptance at different display
scales, with keyboard/IME, assistive technology and audible speech.

### Reader and annotation acceptance

Use actual desktop release bundles and the installed distributions on disposable
profiles. Exercise the same fixture book through legacy URLs, sidebar switches,
note popup activation, note editing and reopening. Confirm that the native
publication instance and saved position remain stable.

- Verify normal focus, Escape, IME and clipboard editing above WebKitGTK and
  WebView2. Test compact read-only notes, editor growth, autosave, Retry and Discard.
- Test PDF native coordinates, comic anchors, fixed EPUB intrinsic page geometry,
  and illustration occurrences in EPUB and raw and wrapped FB2. Compare restored
  marks after resize, zoom, pagination and cache regeneration.
- Check profile backup, old comic anchors, missing originals, stale geometry and
  application close with pending annotation saves.

Record platform, renderer runtime, package hash, scale, fixture and exact outcome.
Controlled probes cover their own geometry and state contracts.

## Linux workspace and shutdown diagnostics

Set `BUSYBOOKS_READER_DIAGNOSTICS=1` for an explicit diagnostic launch of the
release executable to log reader-surface ownership and readiness stages. The
GTK host records kind, session/presentation, backend, build mode and the
creation/realization, ready, payload, native frame, Dart paint, reveal, hide and
failure boundaries. Dart reports the original caught failure code/message/details
and stack before presenting the localized reader-controls feedback. The logs do
not serialize book passages or note/annotation payloads. Keep them with the
launch identity, profile-isolation status, desktop/scaling/theme details and
screenshots in a temporary evidence directory outside maintained source.
Compare first opening, reopening after idle and current geometry after resize;
read readiness stages separately rather than treating a generic feedback banner
as a native failure classification. The header Appearance/View Options menu uses
the primary native menu host and has no secondary-surface readiness sequence.

`prepare_workspace_probe.dart ABSOLUTE_EMPTY_DIRECTORY` copies fixture books and
seeds a new profile using the production store. Set `BUSYBOOKS_COMIC_DECODER` to
the built helper. `probe_linux_workspace.py SEED EVIDENCE` drives the actual
release bundle; `--binary` overrides its path. It requires PyGObject/Gdk/GTK,
xdotool, a private X11 display with a window manager, and a private D-Bus session.
It changes settings only in its disposable desktop configuration.

Send JSON lines on stdin: `launch`, `open`, `resize`, `click`, `hover`, `key`,
`type`, `paste`, `screenshot`, `data`, `close`, `wait`, `quit`. For example,
`{"action":"launch","tag":"reading","file":"reflowable.epub"}` starts a copied
fixture, and `{"action":"screenshot","name":"reading.png"}` captures it.
`close` requests guarded close and reports the process exit; `quit` retires the
driver after the app has exited. Outputs include logs, screenshots and
`native-actions.jsonl`. Profile reuse is restricted to the driver's disposable
`/tmp/busybooks-native-workspace-*` directories. Use fixture-only data for
failure/restore work. Optional nested-Wayland inputs are exposed in `--help`.

`probe_linux_shutdown.py BINARY EVIDENCE --display DISPLAY --window-class CLASS
--xdotool PATH` runs guarded closes under GDB on an explicitly isolated display.
It needs GDB, xdotool and a window manager, and refuses an existing matching app.
Optional `--book`, `--seed-profile`, `--switch-book-views` and `--cycles` select
inputs. BusyBooks Welcome is left idle by default: Tab/Return opens a file chooser there and can
make a subsequent Alt+F4 close only that chooser. Use
`--exercise-template-button` only for the untouched Flutter counter comparison.
Each close produces a GDB log; `outcomes.json` records normal/aborted/segmentation
fault exits and driver errors. It stops on failure without suppressing a crash.
A bounded failed-diagnostic cleanup cannot count as successful application close.
Keep the private D-Bus session, runtime/config directories and settings backend
isolated from the real desktop. Native lifetime checks can additionally enable
the CMake option `BUSYBOOKS_VIEW_RETIREMENT_DIAGNOSTICS` and set the environment
variable of the same name to `1` to record retirement stages and ownership
counters. Production builds leave the option `OFF`. A zero exit alone does not
verify cleanup: pair the widget counters with native lifecycle tracing to
observe engine finalization too. Require actual parent/descendant and engine
finalization, balanced holds and no remaining ownership or contract violations.
Keep `SIGABRT`, `SIGSEGV`, harness failures and GPU health failures separate.
Mesa/Xvfb runs with GPU devices hidden do not qualify the physical desktop
backend. See the unresolved
[Linux shutdown issue](../docs/development/known-issues.md#intermittent-linux-shutdown-abort).

## Memory and performance diagnostics

Compile standalone worker probes to exclude JIT/compiler memory from RSS:

```sh
mkdir -p build/probes
dart compile exe tools/image_header_memory_probe.dart -o build/probes/image-header-memory
build/probes/image-header-memory cover
build/probes/image-header-memory fb2
build/probes/image-header-memory comic
dart compile exe tools/probe_resource_budgets.dart -o build/probes/resource-budgets
BUSYBOOKS_COMIC_DECODER="$PWD/build/linux/x64/release/bundle/busybooks_comic_archive" build/probes/resource-budgets
```

The image probe checks rejection before large JPEG allocations. The budget probe
uses the committed resource-budget fixtures and checks retained output/RSS.
`probe_streamed_epub.dart EXPANSION_EPUB` checks streaming preparation; generate
its optional input outside committed fixtures with
`python3 tools/make_hardening_fixtures.py --expansion /tmp/busybooks-expansion.epub`.
`storage_benchmark.dart` measures store startup, file inspection, position commits
and backup in a disposable profile. Position samples use the production worker
operation with a plain PDF, a cover, and a cover plus 2,500 outline entries.
Compile/run it the same way and redirect JSON
to the external run directory. Timings exclude native rendering and Flutter frames.
Standalone SQLite probes need their resolved native asset; use the pinned Dart
native-asset build output appropriate to the platform.

`book_session_memory_probe.dart` revisits 60 stored books three times, then
opens 60 new books with 100,000-character notes. It also visits 12 members
of one collection with 512 chapter destinations and 512 page labels each.
The regular `test/src/reader/session_lifetime_test.dart` suite uses the same
collection fixture to check retained data after each visit and after close.
It measures cached payloads, checks provider disposal and verifies that only
the current member retains navigation data and that close releases all records.
Run from the repository root with
`flutter run -d linux --profile -t tools/book_session_memory_probe.dart` in a
private desktop. Debug provider history intentionally retains development
objects, so the probe rejects debug mode. It prints samples and the temporary
`result.json` path, then leaves the probe window for normal close. These component
measurements are not total native-browser memory or hardware-independent ceilings.

## Fixture and asset generation

Keep all `make_*.py` generators. They are maintenance inputs even when ordinary
CI consumes committed fixture bytes. Regeneration is deliberate: versions of
Pillow, fonts and RAR authoring can change hashes. Preserve malformed/security
and previous-version reading-data fixtures; repeat relevant validation before
updating checksums. See [format provenance](../test/fixtures/formats/PROVENANCE.md)
and [reading-data provenance](../test/fixtures/reading-data/PROVENANCE.md).

- `make_fixtures.py`: root EPUB 3/PDF fixtures; requires the system Noto Serif font.
- `make_format_fixtures.py`: EPUB 2/KEPUB, FB2 and comics; Pillow and optional
  official RAR 6.x via `BUSYBOOKS_FIXTURE_RAR` (authoring tool not distributed).
- `make_resource_fixtures.py`: optional large/cancellable comics with explicit
  output arguments; Pillow and RAR are authoring dependencies.
- `make_hardening_fixtures.py`: oriented JPEG regression, or optional expansion
  EPUB with `--expansion`.
- `make_resource_budget_fixtures.py`: bounded-write expansion/discard fixtures,
  with optional RAR authoring.
- `make_review_fixtures.py OUTPUT_DIRECTORY`: disposable reader regression inputs.
- `make_typography_fixtures.py OUTPUT_DIRECTORY`: disposable publications and
  byte-identical licensed fonts; Python standard library only. Uses Noto Serif
  from the root EPUB, bundled Liberation Sans and the official `fonts-lato`
  package's Light/Regular/Medium/Semibold/Bold and italic faces. Set
  `BUSYBOOKS_LATO_ROOT` to an extracted package's `usr/share` to run without
  installing fonts. Copies all notices. Punctuation/Unicode and publisher-name
  collisions use publication CSS aliases, without rewriting native font metadata.
- `make_comic_locator_upgrade_fixture.py`: previous-version database/backup fixtures;
  requires the documented local Git revisions and offline populated package cache.
- `make_windows_icon.py`: regenerates the Windows ICO and Flutter header PNG
  from the canonical approved SVG using gdk-pixbuf/librsvg and C++ tools.
  The PNG preserves the SVG shadow filter that Flutter's SVG decoder omits.
- `install_linux_desktop.py BUNDLE`: explicitly registers a stable portable
  bundle in the user's XDG applications/icon directories. Supports `--data-home`
  for disposable registration tests and preserves existing different files
  unless `--replace` is requested. It leaves default file associations alone.

## Upstream integrity

`vendor-manifest.json` records verified official sources, immutable revisions or
releases, upstream paths and checksums. It permits no modified vendor files or
patch exceptions. Preserve all upstream license/notice bytes. See
[dependency provenance](../docs/development/readers.md#dependency-provenance).
Git-sourced repository files must match both the recorded SHA-256 and Git blob
identity, so recalculating only a local file hash cannot bless an edit.

Run the offline inventory/checksum verification and its application-owned
synthetic-fixture tests from the repository root:

```sh
python3 tools/verify_vendor.py
python3 -m unittest discover -s test/tools -p '*_test.py'
python3 tools/verify_vendor.py --platform linux --bundle build/linux/x64/release/bundle --build-tree build/linux/x64/release
```

On Windows use `python`, `--platform windows`, bundle
`build/windows/x64/runner/Release` and build tree `build/windows/x64`.
Bundle verification checks the actual reader vendor tree and copied UnRAR/
WebView2 SDK notices. Build-tree verification compares extracted native source
and SDK files against verified archives. A mismatch, missing/unexpected file or
source rewrite fails verification. CI and both packaging scripts run these
checks before releasing a bundle; Windows staging is checked again after copy.

For an independent authoritative comparison when establishing or changing a
baseline, obtain these exact official inputs and supply their paths:

```sh
python3 tools/verify_vendor.py \
  --upstream foliate=/path/to/foliate-js \
  --upstream pdfjs-dist=/path/to/pdfjs-5.5.207-dist.zip \
  --upstream pdfjs-source=/path/to/pdf.js \
  --upstream unrar=/path/to/unrarsrc-7.2.6.tar.gz \
  --upstream webview2=/path/to/Microsoft.Web.WebView2.1.0.3537.50.nupkg
```

Git checkouts must contain the pinned commit objects. Release archives must
match the immutable digest recorded with their official URL. This checks
upstream contents independently of repository copies and catches a locally
modified tree even if someone recalculates its file hashes. The verifier does
not fetch inputs or rewrite the manifest. Do not modify dependency files for
test setup; verifier tests create only application-owned synthetic fixtures.

`package_linux.sh` and `package_windows.ps1` retain clean build/package procedures;
Windows packaging and qualification are described in the Windows guide. Linux
packaging writes the reproducible tarball and SHA-256 sidecar under
`build/distributions/`; `BUSYBOOKS_FLUTTER_BIN` selects the pinned SDK and
`SOURCE_DATE_EPOCH` optionally selects the archive timestamp.
