# Book workspace and native lifecycle

## Adaptive iPad workspace

The [Files workspace](ipados-files.md) shares the router, reader controller,
renderer protocol and position writer with desktop. At 780 logical points a
permanent panel can leave at least 480 points for the publication. Below
that width the panel overlays the book. Below 560 points the appearance
command and secondary navigation move into the overflow menu. The window,
safe area and keyboard insets govern layout independently of orientation.

The first child of the document stack stays mounted across these changes.
A permanent panel changes its allocation. A temporary panel excludes the
covered document from focus and semantics and intercepts taps only while
visible. Search is a mode of the existing sidebar. It retains the browsing
panel, outline expansion, selection, offsets and filters. The book controller
stores temporary visibility in memory separately from the permanent
`readerSidebar` setting. Only the selected panel and permanent visibility
are written to settings. Thumbnail work still goes through the reader's
bounded page window.

The native view owns document gestures, including WebKit selection and
selection handles. Its eager recognizer is confined to the platform-view
rectangle. The Flutter toolbar, selection strip, sidebar, menus and notes
own touches on their own surfaces. An iPad menu owns a single dialog route
through every submenu depth, and removes that specific route on cancellation.
Commands recheck policy and book ownership. More Actions stays disabled
while the reader verifies a new original and loads its capabilities. If
opening fails, the menu exposes the available recovery commands, including
Locate when supported. Appearance uses the same
capability rules, acknowledgements, saved profiles and rollback as desktop.

The selection strip replaces the location bar at the same height. WebKit
owns handles, Copy and system Look Up. The four named swatches apply a
highlight directly, including during a manual selection with Search open.
The book icon identifies the separate online dictionary. Touch annotation
buttons use 44-point targets. Text indicators stack along the outside margin.
Each live document has a weakly held snapshot of the two DOM boundary points.
A navigation intent belongs to the current view, section, revision and CFI.
Changing either endpoint transfers ownership to the reader. A layout restore
carries the original ownership with the selection, including PDF logical
offsets. Unchanged native ranges stay untouched. Never infer origin from time.

Choose Add Region or press ⇧⌘R to start a region. A primary pointer draws a
preview. When the toolbar keeps focus, Flutter forwards region keys to the
active renderer request. Native keys use the same adapter functions. The
session and request must match on both sides. A canceled preview releases
its keys. Arrow keys move the initial preview and Shift+Arrow changes its
size. Confirm with Save or Enter after an edit. Both dimensions must measure
at least eight CSS pixels in the live target. Escape, a second contact or
pointer cancellation abandons the operation.
Persist PDF page space, intrinsic artwork coordinates or the normalized
structural image anchor, as appropriate. A two-tone outline and shaded
surround distinguish the preview from the saved mark. After the write
completes, the confirmation links to Annotations through the current
command registry. The link expires with the reader session.

Keyboard menus focus the first enabled row on request. Arrows traverse
choices and submenus. Escape returns one level or dismisses the owned route.
The initiating control can reclaim focus only on the same active route.
Changing the book or session cancels any pending choice.

`AnnotationPopoverPresentation` owns one editor for a captured book, session,
annotation and presentation. A Flutter route shows a read-only view or an
explicitly requested editor. The compact sheet and anchored presentation
use the same state. The read view uses the selection strip's color swatches.
Its owned menu keeps note and annotation deletion separate from editing.
The note title and actions stay pinned while the body scrolls, including
when the software keyboard reduces the height of a floating window.
The editing controller keeps its selection and composing
range during save acknowledgements. Only a matching discard revision can
replace its text. The draft service starts the first iPad save on the next event
turn. Subsequent edits to the same note share a deadline 180 ms after the
previous write started. Explicit save and lifecycle flush bypass the delay.
Writes serialize by annotation. The renderer sees changes to identity, anchor,
type, color or note presence. Editing the body of a nonempty note leaves the
rendered mark alone. Only the search panel tracks keyboard inset changes.
Search and filters use effective draft text.
Leaving the reader drains drafts before closing the reader, saving the
position and ending Files presentation. Inactivity requests a further flush.
A forced termination can still lose a write that has not committed.

## Shared ownership and desktop presentation

`/read/:id` is the book workspace. The router redirects saved `/notebook/:id`
and `/split/:id` links into it. Legacy Notebook links also request the
Annotations sidebar. On desktop the header, sidebar and native document use the existing
frame and its fixed sidebar width. The document session remains active
while templates, annotations or search results change in the sidebar.

| Owner | Responsibility |
| --- | --- |
| `BookWorkspaceScreen` | Active book, shared header, sidebar allocation and measured reader visibility |
| `bookSidebarProvider(bookId)` | Navigation panel, outline expansion, offsets, selected annotation, sort and filter |
| `ReaderController` | Native publication, measured bounds, focus, navigation, appearance, selection and narration coordination |
| `annotationDraftsProvider` | Captured annotation sources, serialized note saves, revision tracking, failures and flush coordination |
| `bookSearchSessionProvider` | Query, scopes, rendered-book results, saved-record results and their activation guards |

A new book invalidates callbacks from the old session. Sidebar changes update
the existing native allocation. The short-lived narrow sidebar and shared
application dialogs can temporarily cover the native surface. The renderer
acknowledges measured geometry before reveal, guarding stale focus requests
and preserving PDF reading positions through relayout.

## Book changes and recovery

File, collection and passage navigation validate the destination before
closing the current reader. The outgoing session captures its final location
and saves pending edits before the route changes. A failed save leaves the
source available for retry. When a restored route already names another book,
the destination displays its own Retry action. The action expires when a newer
attempt supersedes it or the active book changes.

Renderer messages supply immutable snapshots for selections, locations and
outline records. The collection keeps lightweight entries. Position updates
share the existing membership index and replace only the active reading
progress. A staged destination can retain its own outline during a switch.

The publication handles selection and Tab traversal locally. It forwards
trusted shortcuts to Flutter for command resolution. Page navigation and
speech use separate capabilities so a final spread can still have another
page to read aloud.

## Annotations

Highlights mark selected text, Bookmarks save a location, and Regions mark visual
content. Each record has a stable ID, anchor, color and creation time. A note is an
optional property. The native selected-text menu offers Highlight and its colors,
Copy, Search in This Book, Look Up and Read Aloud as applicable. Add Region enters
the renderer's rectangle selection mode for the current supported surface.

The Annotations sidebar lists compact location rows. Its native Sort menu offers
Book order, Recently added and Type. Filter offers a type choice and an independent
With notes only checkbox. Draft text participates in that filter immediately.
Activating a row navigates to the saved location. The document exposes contextual
activation on rendered annotations and annotation indicators.

## Contextual notes

GTK renders the interactive annotation surface as an overlay sibling of WebKit.
Windows uses an owned Win32 popup above its WebView2 content. Application code
positions the popup from the current annotation geometry and the measured reader
viewport. Notes use the primary application's native popover channel. The reader
channel transmits the stable annotation identity, anchor, color, note-presence flag
and geometry. Each popup listens to its own native identity and reader activation.

The popup starts in read-only mode and enters editing explicitly. The bounded
native text control grows with the note, and its local cursor and IME state
survive ordinary save acknowledgements. Escape exits editing first. Dismissal
keeps protected text in the annotation draft service. If the measured annotation
leaves the viewport, its contextual popup closes.

## Persistence and search

Notes use the same captured-source and conditional-update workflow for every
annotation type. A pending initial insertion is coordinated with subsequent
revisions. Retry and Discard use the draft's recorded source and baseline.
Delete Annotation uses the existing confirmation and pending-write hold.
Close, export and backup use the established flush-before-action paths.

Book Text searches the active publication where supported. Annotations and
Bookmarks search saved annotation text and notes, including effective protected
drafts. Scope, session and source checks protect direct and deferred navigation.
The header query and temporary results sidebar retain their existing ownership.
On iPad the category and scope labels can use the available sidebar width
and wrap. When enlarged type makes a result taller than the list viewport,
selection reveals the start of its excerpt so the remaining lines can be
read by scrolling.

## Qualification

Use the pinned toolchain, disposable profiles and the native distribution
procedures. Capture geometry, focus, IME, clipboard and recovery outcomes from
actual WebKitGTK and WebView2 applications. The release records distinguish
controlled probes, native components, application runs and installed packages.
See [development tools](../../tools/README.md) and [release acceptance](releases.md).
