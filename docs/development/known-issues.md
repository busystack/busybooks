# Known issues and qualification limits

## Intermittent Linux shutdown abort

**Release blocker.** Under X11, including ARM64 Xvfb with Mesa on Flutter
3.50.4, closing a window can abort inside `g_mutex_clear` during Flutter GTK
object disposal. The guarded-close driver stops on the first abnormal exit.
Use an isolated display and disposable profile. Capture the GTK and raster
stacks, identify the mutex and owner in the same execution, and check the
database after a failure. A clean series of exits cannot establish a fix.

Keep these failure paths distinct.

- A queued redraw used a destroyed child renderer while raster presentation
  still held its parent. The application retains descendants through view
  retirement, drains normal references, finalizes on the GTK thread and
  balances application holds. Embedded views must never own main-window
  quit. The primary engine must answer GTK settings notifications.
- GTK can clear a locked Flutter presentation mutex during raster work.
  To identify it on ARM64, stop on GLib's nonzero branch after the load.
  Match the disposal object's mutex address to the saved raster object
  and the lock and unlock instructions around its return address. Verify
  offsets against the exact library build. The race also occurs without
  the primary view retirement binding. A minimal animated Flutter app
  using `window_manager` 0.5.2, a close listener and no BusyBooks code
  reproduced the same locked mutex during disposal. Registration alone
  also reproduced an abort at a different mutex offset. Compare each
  against the unmodified Flutter template before assigning ownership.
  Retaining GTK objects through finalization cannot prevent earlier
  `dispose` calls. Never force engine teardown or suppress the abort.
- A raster thread can fault during process exit even in a stock Flutter
  application under Mesa. Distinguish this signal from the GLib abort.
- NVIDIA EGL has also faulted during process exit. Check driver and kernel
  logs on physical hardware separately from software-rendered tests.

See the [guarded-close driver](../../tools/README.md#linux-workspace-and-shutdown-diagnostics)
and [desktop renderer constraints](desktop-controls.md). Recheck with and
without an active reader, pending writes and secondary presentations.

## GTK accessibility/input risk after strict-Snap qualification

GTK's AT-SPI keyboard listener traversal can reenter on client disconnect
and remove the active list node. A crash during ordinary input remains
unresolved. Inspect the actually loaded GTK runtime for the
[upstream correction](https://github.com/GNOME/gtk/commit/e6372d2923d04bb2bdc88fa526ca57704ca2664a).
Do not disable accessibility or patch library callbacks. Stale nodes,
timeouts and complex input-method composition need explicit testing with
assistive tools on an installed package.

## Selection controls and reported freeze

Desktop selection uses the primary window menu service. Dismissal on resize
and subsequent keyboard input need regression coverage. The original freeze
has no confirmed cause. Annotation notes use the shared workspace editor.
See [workspace ownership](reading-workspace.md#contextual-notes).

## iPad reader

The deployment target is 15.0. PDF needs APIs available from 26.2 and the
oldest reader runtime exercised is 26.7.3. Keep capability checks and the
[Files restrictions](ipados-files.md). Recheck native selection handles,
accessibility, offline provider access, WebKit process recovery and physical
input on a signed build. Simulator and controller coverage cannot close
these gates. Accessibility audits can flag short publication text fragments
near links as small hit areas. In EPUB Two the trailing period is exposed
as static text. The adjacent backlink can report itself as unreachable
to XCTest while a tap at its center navigates correctly. Check the
identified WebKit node and adjacent link with VoiceOver before classifying
that finding. Retain the full audit and the unmarked comparison.

In a scrolling PDF, rotating a zoomed page and choosing Fit page can leave
the top of that page outside the viewport. Fit changes the page dimensions
while retaining the reading anchor. Check the rendered heading, viewport
offset, footer and selected thumbnail separately.

Verify ⇧⌘R and Escape on an external keyboard. XCTest can report a
synthesized shortcut without the expected preview or menu dismissal.
Use the [independent preview check](../../tools/README.md#ipad-reader-qualification)
to distinguish shortcut delivery from confirmation.

Long total frame spans during automated typing remain under investigation.
Compare XCTest bulk entry with individual software key taps and real typing.
Report the time before build separately from build and raster. At 375 × 486,
the software keyboard can disappear after XCTest enters several lines at
once while the note still shows a caret. Verify a visible, tappable letter
before and after entry. Capture keyboard and accessibility work on the
main thread with and without UI automation.
A skipped lifecycle callback or forced kill can interrupt an outstanding
write. See [draft persistence](reading-workspace.md#adaptive-ipad-workspace).

## Distribution and desktop coverage

- Use WebKit helpers and injected bundles from the same staged runtime as
  the Snap's WebKit library. Mixing them with the GNOME extension's version
  can terminate the content process before rendering.
- Native Wayland corner clipping, fractional displays, removable media,
  audible Speech Dispatcher output, screen readers and high contrast need
  physical acceptance. Include chooser and portal checks under confinement.
- The macOS Flutter test host exercises shared code and platform variants.
  It has no qualified desktop runner. Linux ARM64 does not establish x64
  package behavior. Verify the [Windows installer](windows.md#packaging-and-installation)
  and file associations on native Windows.
- Keep [format exclusions](readers.md) and [resource budgets](storage.md#publication-resource-budgets)
  in effect. Follow the [installed release procedure](releases.md).
