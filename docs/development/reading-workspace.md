# Book workspace and native lifecycle

The [iPad Files workspace](ipados-files.md) shares the book route, controller,
renderer protocol and position writer. It presents a touch header, the native
reader and previous/next controls. Leaving a reader flushes its locator and
releases the file presenter. The sidebar and keyboard behavior below describe
the desktop workspace.

`/read/:id` is the book workspace. The router redirects saved `/notebook/:id`
and `/split/:id` links into it. Legacy Notebook links also request the
Annotations sidebar. The header, sidebar and native document use the existing
desktop frame and its fixed sidebar width. The document session remains active
while templates, annotations or search results change in the sidebar.

| Owner | Responsibility |
| --- | --- |
| `BookWorkspaceScreen` | Active book, shared header, sidebar allocation and measured reader visibility |
| `bookSidebarProvider(bookId)` | Navigation panel, outline expansion, offsets, selected annotation, sort and filter |
| `ReaderController` | Native publication, measured bounds, focus, navigation, appearance, selection and narration coordination |
| `annotationDraftsProvider` | Captured annotation sources, debounced note saves, revision tracking, failures and flush coordination |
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

## Qualification

Use the pinned toolchain, disposable profiles and the native distribution
procedures. Capture geometry, focus, IME, clipboard and recovery outcomes from
actual WebKitGTK and WebView2 applications. The release records distinguish
controlled probes, native components, application runs and installed packages.
See [development tools](../../tools/README.md) and [release acceptance](releases.md).
