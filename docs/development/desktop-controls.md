# Desktop control contracts

Reference: BusyMark commit `7008772` in the adjacent, unmodified BusyMark checkout.
This review covers application-owned presentation under `lib/`, both native reader
hosts, and owned reader assets. The older `desktop-ui-audit.tsv` records the
previous popup migration; the control-specific decisions below supersede its
broad primitive classifications.

`desktop-control-contracts.json` inventories every permitted direct control
constructor by source, owning class, constructor and exact occurrence count. Its
reference names identify the actual BusyMark construction, not a file-wide
exemption. `desktop_presentation_architecture_test.dart` checks that inventory;
adding another direct control requires a specific reviewed contract. Feature
screens normally compose the shared controls below.

## Shared rendering contracts

All BusyMark design symbols in this table refer to
`lib/src/app/busymark_design.dart`, unless another file is named.

| BusyBooks component | Specific BusyMark reference and construction | Disposition |
| --- | --- | --- |
| Header/compact icon buttons | `BusyMarkHeaderIconButton`, `BusyMarkCompactIconButton`: Yaru icon style, semantic neutral foreground, tight shared size/padding, Yaru focus border, explicit accessible name | Retained; all visible hints use the corrected shared tooltip host |
| Tooltips | `BusyMarkTooltipStyle`, `app_theme.dart:tooltipTheme`, Flutter Tooltip's themed Container/Center/Text composition: black 80%, white text, white 10% 1px border, 8px radius, 10/6 padding, body-medium 14px, 30px minimum, 450ms wait, 100ms exit, 150/75ms fades | GTK defaults and Windows common-control tooltip removed. The primary application resolves and paints the shared theme at the actual text scale/DPR; hosts composite those RGBA pixels, without another engine or book capture. Below-center placement is clamped to window edges; host has no focus/input ownership |
| Ordinary and semantic push buttons | `BusyMarkPushButton`: standard uses neutral FilledButton; suggested/destructive use ElevatedButton and the existing semantic role colors. Geometry and every interaction state come from the same shared Yaru button style | Direct feature TextButtons converted to the existing semantic component |
| Closed menu selectors | `BusyMarkPopupSelector.triggerBuilder`: TextButton with outlined-button neutral foreground/icon state properties, reference padding, label, 8px gap and 16px down arrow | Retained exact reference trigger; native menu alone is not its visual contract |
| Combo rows | `BusyMarkComboRow`: complete row owns hover/focus/activation, YaruListTile.square, bounded value/arrow, disabled foreground, native checked choices | Reused for Reading scope/default selectors and all preference values |
| Action/switch rows | `BusyMarkActionRow`, `BusyMarkSwitchRow`, `_BusyMarkSwitchState`: YaruListTile.square, neutral row hover, shared title/subtitle/trailing alignment, real YaruSwitch and enabled state | Reused; no per-screen geometry/colors |
| Settings groups | `BusyMarkGroupedList(filled: true)` and `workspace/presentation/settings_screen.dart`: filled rounded grouped surface, separators, shared row geometry, settings-page padding 24/14/24/32 | Reading scope, format, typography and actions now composed in these groups |
| Sidebar navigation/records | `BusyMarkSidebarNavigationTile`, `_BusyMarkSidebarRecordRowState`: clipped neutral selected surface, Yaru row geometry, owned keyboard focus, shared hover | Retained throughout Welcome, library, reader, search and font results |
| Reader tree and annotation navigation | `workspace/presentation/workspace_screen.dart:_SidebarRowSurface`: 8px clipped surface, semantic selection, neutral hover, one activation owner | Explicit shared neutral hover retained/corrected. Chapter names remain accessible without chapter-title tooltips |
| Search field | `app/busymark_search_field.dart:_BusyMarkSearchFieldState`: shared themed TextField, search prefix, ordinary themed clear IconButton, local editing shortcuts | Retained precise existing component; native text context menus and IME ownership preserved |
| Grouped text entry | `BusyMarkGroupedTextEntry`: borderless themed TextFormField inside YaruListTile.square, same row/subtitle/error construction | Retained for note, metadata and prompt editing; native text context menu only |
| Shortcut badges | `app/keyboard_shortcut_badge.dart:BusyMarkKeyboardShortcutBadge`: neutral control fill, subtle border, 4px radius, 8/2 padding, Ubuntu Mono/fallbacks, wrap opportunities and original accessible label | Adapted without changing bindings or keymap model |
| Shortcut page/editor | `workspace/presentation/keyboard_shortcuts_settings.dart`: filled command groups with trailing badges; current/proposed group, explicit recording row, feedback/conflict group, standard Cancel and suggested Assign, remove/restore action group | Replaced the flat list and bare capture form; BusyBooks retains conflict rejection and persistence semantics |
| Dialog shell/buttons | `BusyMarkDialogShell`, `BusyMarkDialogButton`, `BusyMarkPushButton`: themed neutral dialog surface/shape, native-style titlebar, bounded scrolling contents and semantic footer actions | Retained repaired shared modal lifetime; route completion precedes caller-owned controller disposal |
| Toast/action | `app/busymark_toast.dart:_BusyMarkToastSurface`: popover-colored decorated surface, transparent ink owner, 16/8 surface padding, semibold body-medium message, themed TextButton action and compact dismiss icon | Retained this specific reference construction. This is the only toast action contract; no general TextButton exemption |
| Surfaces/status/loading | `BusyMarkSurface`, `BusyMarkGroupedSurface`, `BusyMarkStatusBox`, `BusyMarkBanner`, the reference workspace spelling dialog Yaru spinner and Writerside-template Yaru linear progress: semantic fills, themed shape and native card shadows, semantic action buttons | Retained; startup root now explicitly uses the semantic view fill |
| Menus | `BusyMarkMenuButton`/header menu composition, with BusyBooks' existing `NativeMenuService` and GTK/Windows hosts | Commands, submenus, separators, checks/radio, disabled entries, icons and shortcut labels stay native. Presentation failure produces the existing notification; no Flutter menu fallback |

## Command availability and shortcuts

`AppCommandPolicy` evaluates the current route, workspace, search and reader
state. A hidden command has no shortcut in that context. A disabled command
can still appear in a menu and reserve its Flutter shortcut. The registry
checks availability again before execution. Native document input prefers
an enabled document command when a binding also has an application command.

The reader forwards the DOM key, physical code, modifiers and repeat flag.
Flutter resolves the logical key against the active keymap and honors each
activator's repeat policy. Physical codes distinguish keypad keys and shifted
punctuation. Typing, composition, selection and ordinary Tab traversal stay
inside the publication. The native focus check and shortcut capture still
apply before a command can run.

`resolveKeymap` computes effective bindings and displaced defaults together.
The shortcut editor checks its original settings snapshot before publishing
an assignment. The latest save controls the retry banner. Retry writes the
current settings so it preserves edits made after a failure.

## Read Aloud

Each spoken passage has an utterance ID. Speech Dispatcher message numbers
and Windows SAPI stream numbers are scoped to the native adapter. Only a
matching natural completion can advance continuous reading. Cancellation,
replacement, a selected passage and the last page all end that sequence.
Changing voice or speed while paused updates the saved settings immediately
and restarts the same passage when playback resumes.

The System choice restores the platform default. Linux opens a fresh
Speech Dispatcher connection when leaving a named voice. Windows clears the
SAPI voice token. Large voice catalogs open in ranges of up to 128 choices
per menu so all variants remain reachable within the native menu limit.

## Shared control boundaries

Feature screens import `app/busybooks_design.dart`, which only exports public
controls and styles. Libraries under `app/design/` import their dependencies
directly. Tokens and semantic colors support higher-level controls. The toast
overlay imports tokens, colors and header buttons directly, so native menus can
report errors through the overlay without bringing the menu code back into it.

The architecture test checks all design libraries for Flutter menu fallbacks.
It also checks the application's imports and exports for cycles, including
conditional branches. Flutter generates reciprocal imports for localizations,
so only cycles entirely within the generated localization directory are exempt.

## Screen and consumer review

Paths below are relative to `lib/src/`. The named constructions above apply to
all their normal, empty, loading, error and recovery branches.

| Sources | Visible controls and final composition |
| --- | --- |
| `app/busybooks_app.dart`, `app/app_theme.dart`, `app/desktop_frame.dart`, `app/linux/*` | Stable router/window/overlay ownership retained. Header and window controls use shared HeaderIconButton/hint; theme geometry follows the reference semantic button, input and surface definitions |
| `app/startup_failure.dart`, `app/busybooks_toast.dart` | Startup DialogShell with standard/suggested actions on explicit view fill; toast surface/action follows the exact reference above |
| `app/busybooks_dialogs.dart`, `app/product_actions.dart`, `app/busybooks_main_menu.dart` | Properties, About, confirmations, file recovery, export, error and text prompts all use the shared modal route, DialogShell, semantic actions and grouped entries/rows; native main menu and header trigger |
| `app/busybooks_about_dialog.dart`, `app/design/dialogs.dart:BusyBooksDialogIdentity` | About follows `busymark_dialogs.dart:_BusyMarkAboutDialog`, `_AboutVersionTag` and `busymark_dialog_identity.dart:BusyMarkInformationalDialog`/`BusyMarkDialogIdentity`: 420px shell, fixed untitled close bar, scrollable 16px content inset, centered 128px existing logo and bold headline, muted tagline, accent version pill and filled License/Website/Source-code action rows. The existing DialogShell supplies the same informational geometry; modal ownership is unchanged |
| `workspace/presentation/welcome_screen.dart` | Filled Create/Open groups, ActionRow, SidebarNavigationTile, StatusBox, native recent-item context menus and shared search/header controls |
| `library/presentation/collection_screen.dart` | Grouped book cards/rows, shared sidebar and search controls, neutral PopupSelector for sort/view, semantic file actions and native Book menu; themed progress and status branches |
| `book_workspace/presentation/book_header.dart`, `reading_location_control.dart`, `book_context_menu.dart`, `book_workspace_screen.dart` | Shared header and native book menu, read-only location, reader and navigation sidebar |
| `reading/presentation/reader_screen.dart`, `reader_sidebar.dart` | Shared header/compact controls, SidebarRecordRow and neutral tree-row activation, native panel selectors/context menus, shared status/retry/progress. No chapter-title tooltip; action-only hints use the same shared tooltip |
| `reading/presentation/appearance_menu.dart`, `selection_menu.dart`, `speech_menu.dart` | Existing native checked/radio menus; no secondary view or fallback. Header trigger has the same neutral button/hint contract |
| `reading/presentation/appearance_panel.dart` | Reading scope and format defaults integrated into a filled group; publisher/font/size, page appearance, PDF/comic options, advanced typography, reset/save defaults all in filled shared groups. All original capabilities/preferences/ownership retained |
| `reading/presentation/font_chooser.dart` | Same settings padding, shared search entry and record rows; standard Close and Refresh/Retry. Narrow scaled heading truncates visually while retaining its accessible name; requests, previews, selection and cancellation unchanged |
| `reading/presentation/reader_panel.dart` | Retained primary-window Look Up surface with shared titlebar close, standard Retry/full-entry actions, shared spinner/error text. Request cancellation and reader session ownership unchanged |
| `annotations/presentation/annotation_popover.dart` and the native popup hosts | Note controls over the document, application-owned state, semantic actions, and separate geometry and editing channels |
| `search/book_search_widgets.dart`, `book_search_session.dart`, `app/busybooks_search_field.dart` | Shared search entry/clear action, neutral scope/filter selectors, SidebarRecordRow result activation, native result menus, shared Banner/StatusBox/progress and semantic recovery actions |
| `app/settings_screen.dart`, `app/keyboard_shortcuts_settings.dart`, `app/keyboard_shortcut_badge.dart` | General, Accessibility, Data, Reading and Shortcuts use the same filled group/page/row patterns; responsive sidebar selector uses neutral PopupSelector. Shortcut editor owns capture/focus and releases it on all dismiss paths. Late save completion checks that its own dialog remains current before closing; it cannot pop the Settings page during reverse transition |

## Native hosts and reader assets

`linux/runner/reader_host.cc` and `windows/runner/reader_host.cpp` now only position,
composite, dismiss and expose the accessible name of the shared tooltip frame.
They no longer choose tooltip font, padding, border or palette. GTK popup is
pass-through/non-focusable; Windows uses a no-activate transparent layered window.
Activation, key input, deactivation, metrics/theme/scale changes and disposal
invalidate the owned hint. Menu and text-menu hosts remain the existing native
implementations. Annotation controls use a separate native GTK overlay or owned Win32 popup.
The accepted GTK view-retirement and Snap layout implementations are untouched.

Owned `assets/reader/reader.js`, `reader.css`, `bootstrap.js` and the remaining
owned `.mjs` modules contain no application toolbar, text-input form or Material
menu. Saved-region buttons are transparent publication-coordinate hit targets
with focus/selection outlines. Image/footnote HTML dialogs display publication
content with publication typography/colors and a backdrop; they add no app
button/menu styling. Region guidance and loading use the existing platform menu
font and resolved canvas/foreground variables. These publication presentations
are preserved; vendor assets are untouched and separately integrity-checked.

## Linux display backend and native decorations

BusyBooks prefers X11, including XWayland on a Wayland desktop. The Linux
runner sets `GDK_BACKEND=x11,wayland` before GTK initializes. This applies to
Android Studio, `flutter run -d linux`, and bundled executable and desktop
launcher starts. The strict Snap declares the same order and retains the
`x11` and `wayland` interfaces. The Snap launcher clears the GNOME runtime's
backend assignment after the command chain so the Linux runner can apply the
default. GTK falls back to native Wayland when it cannot open an X11 display.
Backend selection occurs at startup.

The runner defaults to GTK image surfaces (`GDK_RENDERING=image`) when X11
leads the backend list and accepts a connection. The connection check respects
GTK's `--display` option. Image surfaces prevent black frames during X11 and
XWayland window activation. Wayland-first launches and fallback after a failed
X11 connection keep GTK's normal surface selection. An explicit `GDK_RENDERING`
value takes precedence. Flutter and WebKit retain their existing renderer
selection. See [GTK rendering options][gtk-backend].

For a deliberate native Wayland launch, set `GDK_BACKEND=wayland` before
starting the standalone executable or `flutter run -d linux`. For Snap
diagnostics, open `snap run --shell busybooks` and run
`GDK_BACKEND=wayland exec "$SNAP/busybooks"` inside that confined shell with a
disposable profile. The Snap manifest supplies its preference during normal
launcher use. See [GTK backend selection][gtk-backend],
[Snap X11 interface][snap-x11], and [Snap debugging][snap-debug].

The GTK runner creates an `HdyApplicationWindow` with a transparent `FlView`
inside a `GtkOverlay`. GTK and libhandy own the window decorations. Flutter's
default OpenGL renderer creates a Wayland subsurface above the GTK
parent buffer. Libhandy's GTK drawing clip cannot clip that separate buffer.
XWayland uses Flutter's GTK OpenGL renderer and restores native corner clipping
for normal windows. Native Wayland retains the reader transparency correction
and the corner clipping limitation. Flutter 3.50.3 includes the fix for the
reported mixed-scale subsurface issue.
XWayland can have compositor-dependent fractional scaling and provides weaker
display-level isolation between X11 clients. A strict Snap run under Flutter
3.50.1 hit an X11 renderer mutex abort on shutdown. A Flutter 3.50.4 ARM64
release also aborted during [shutdown under Xvfb](known-issues.md#intermittent-linux-shutdown-abort).
Linux shutdown remains a release blocker. See the
[Flutter 3.50 release notes][flutter-linux-renderers],
[Wayland subsurface protocol][wayland-subsurface],
[mixed-scale issue][flutter-mixed-scale], [XWayland architecture][xwayland],
and [shutdown investigation](linux-shutdown-mutex-followup.md).

The entry point and feature files that use foundational Flutter APIs import
`widgets.dart` or the narrower APIs they use. The shared design system retains
`MaterialApp.router`, theme integration, localization and the framework
primitives used to implement BusyBooks controls.

[flutter-linux-renderers]: https://docs.flutter.dev/release/release-notes/release-notes-3.50.0
[wayland-subsurface]: https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-wl_subsurface
[flutter-mixed-scale]: https://github.com/flutter/flutter/issues/196476
[gtk-backend]: https://docs.gtk.org/gtk3/running.html
[snap-x11]: https://snapcraft.io/docs/reference/interfaces/x11-interface/
[snap-debug]: https://snapcraft.io/docs/how-to-guides/snap-development/debug-snaps/
[xwayland]: https://wayland.freedesktop.org/docs/book/Xwayland.html

## Verification boundaries

Production BusyBooksApp/GoRouter tests reproduce backdrop/Escape dismissal while shortcut persistence is held, retain the Settings route, and cover the complete Reading Settings page,
font chooser, shortcut groups/editor/capture/conflicts/persistence, annotation sidebar and native sort and filter choices. Host-packet tests assert the actual tooltip
RGBA frame, resolved theme/text scale, timing and dismissal on Linux and Windows.
The complete suite retains modal input protection, reader/draft preservation,
menu failure notification, read-only location, and absent Go To/chapter hints.
Physical platform evidence and executable identities are recorded with execution
logs outside tracked source. Passing source/widget checks alone does not establish
Windows native or installed-package visual acceptance.
