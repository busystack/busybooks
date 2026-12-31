# Opening books from Files on iPad

Use **Open Book** on Home or **More Actions → Open Book** in a reader. In a collection, **Add Books**
allows multiple selection. Tap a cover to read it. **Back to Collection**
returns to that collection and **Home** returns to Recent. Use the arrows
below the book to change pages. The center label shows the current reference
and progress. For PDF it shows the physical page, starting at 1.

BusyBooks reads the original in its current location. Keep it accessible in
Files. Reopen a book from Recent or a collection after terminating the app.
If access has expired, use **Locate Book** to select the same bytes again.
The recovery dialog also offers Retry for transient failures. A different
book at the old location cannot inherit the saved position. Open different
content separately through **Open Book**. A provider may need to download
the original, even if the app still has rendering resources.

## Supported inputs

- EPUB 2, EPUB 3, fixed-layout EPUB, FB2, FBZ, FB2.ZIP and CBZ use the
  [existing preparation and rendering engines](ipados-reader.md).
- PDF requires iPadOS 26.2 or later. The application still targets 15.0.
  The oldest tested reader runtime is 26.7.3.
- In Files, choose **Open With** and **BusyBooks** for associated types.
  The runner declares the system EPUB and PDF types and imports FB2, FBZ
  and CBZ identifiers, all with an alternate viewer role. Files can report
  a compound FB2.ZIP as an ordinary ZIP. Select it in BusyBooks, which
  checks the complete suffix before granting access. The app has no
  system-wide ZIP association. CBR remains disabled.
- Search on Home can find stored notes and bookmarks without the original.
  Select **Locate Book** to restore access for reading. A move does not
  transfer annotations to a different publication.
- **Settings → Data** opens the native Files picker for portable backup
  and restore. **Export Annotations** in a book's actions opens the same
  export workflow for Markdown. See [the backup contract](storage.md).
- Desktop window management and Move Book remain unavailable.

## Selection, storage and recovery

The locked file selector imports a copy on iOS. The app instead presents
[UIDocumentPickerViewController](https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller/init(foropeningcontenttypes:ascopy:))
with `asCopy: false` from the active scene. `LSSupportsOpeningDocumentsInPlace`
enables in-place URLs. The single Flutter scene forwards file contexts at
[connection](https://developer.apple.com/documentation/uikit/uiscene/connectionoptions/urlcontexts)
and [while running](https://developer.apple.com/documentation/uikit/uiscenedelegate/scene(_:openurlcontexts:)).
The Swift broker queues pending URLs until the root navigator is ready.
Flutter URL routing is disabled for external input. The same guarded opening
path handles both entry points.

1. `Documents.swift` temporarily starts [security-scoped access](https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource())
   and creates a [minimal bookmark](https://developer.apple.com/documentation/uikit/providing-access-to-directories).
   The channel returns a display location and an opaque credential. Each
   successful access has one matching stop. Resolution uses `withoutUI` and
   `withoutImplicitStartAccessing`. The macOS security-scope flags are
   unavailable on iOS. No bookmark entitlement is required.
2. The existing database worker requests a read through a reply port. Only
   the main isolate calls the document channel. A serial native queue resolves
   the bookmark, renews stale data while authorized, and uses the URL supplied
   by the [coordinated accessor](https://developer.apple.com/documentation/foundation/nsfilecoordinator/coordinate(readingitemat:options:error:byaccessor:)).
   This lets the provider supply different bytes for reading at a temporary
   URL without making that URL the stored location. The read requires a
   regular file, rejects final symlinks, and compares device, inode, size
   and timestamps across the read and against the final pathname.
   On My iPad can resolve a bookmark into Recently Deleted. The app treats
   an exact `.Trash` directory component as missing at selection, bookmark
   resolution and coordinated read. Apple's [trashDirectory](https://developer.apple.com/documentation/foundation/url/trashdirectory)
   points inside the app sandbox on iOS. External providers can implement
   deletion differently, so repeat the removal check for each provider.
3. The worker owns a unique directory below Application Support
   `cache/documents`. An exclusive private file receives 256 KiB chunks.
   Native source limits are 64 MiB for the FB2 family, 256 MiB for EPUB
   and PDF, and 1 GiB for CBZ. The check reserves another 64 MiB free.
   The existing archive, expansion and cache limits still apply.
   [Cancellation](https://developer.apple.com/documentation/foundation/nsfilecoordinator/cancel())
   interrupts coordination and is checked inside the copy loop. The worker
   waits for completion before deleting partial or complete staging. Under
   the profile lock, startup removes abandoned staging directories.
4. Native SHA-256 must match inspection of the staged bytes. Reopening and
   locating also require the existing book ID. A successful transaction
   updates the original location and its bookmark. A moved grant follows
   the resolved location. Other authorized copies remain candidates.
   Catalog browsing does no provider I/O. Every open and preparation verifies
   an authorized original before reusing any rendering cache.
5. The reader receives only the existing private resource index, vetted
   cache or PDF snapshot. Neither external paths nor credentials enter the
   reader channel. The WKWebView scheme, integrity checks, CSP and navigation
   restrictions are unchanged. During reading, a separate coordinated digest
   check installs an [NSFilePresenter](https://developer.apple.com/documentation/foundation/nsfilepresenter)
   for the original. Backgrounding removes the presenter and releases its
   scope. Change notifications and resume trigger revalidation. A failed
   check closes the renderer and offers recovery. Leaving the reader flushes
   the session and stops observation. The existing position writer persists
   PDF points, comic pages and text locators.

### Database and privacy

Opening a Files-enabled profile adds `document_authorizations` transactionally
to schema 2. Each row has a composite foreign key into `locations(book_id,path)`
with cascading deletion and a bounded nonempty bookmark BLOB. Location history,
collections, reading preferences and locators keep their existing formats.
Profiles without a Files broker need no new table. Portable backups explicitly
project public location columns and never serialize the credential table.
Restored records without local authorization need Locate Book.

Treat the live database and its WAL as private. Never export them as test
evidence. The app manifest declares [required API reasons](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
3B52.1 for timestamps on user-authorized files, C617.1 inside the container
and E174.1 for free space. The picker needs no iCloud entitlement, shared
Documents directory, background mode or network exception.

## Repeating qualification

Follow [the simulator and local signing procedure](ipados.md). Use the normal
application target with its existing development identifier on hardware.
Use disposable copies from `test/fixtures` and `test/fixtures/formats` in a
new Files folder outside the app container. Never replace a user's books.
The isolated [engine target](ipados-reader.md) cannot qualify Files access.

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
python3 tools/verify_vendor.py
node tools/reader_logic_probe.mjs
flutter test --no-pub test/src/ipados_test.dart test/src/document_access_test.dart
flutter build ios --simulator --debug --no-pub
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Debug -destination "platform=iOS Simulator,id=$IPAD" \
  -parallel-testing-enabled NO test -only-testing:RunnerTests
flutter build ios --release --no-codesign --no-pub
```

- Cancel the picker from Home and a reader. Open each supported format, then
  try a damaged PDF, a protected EPUB, an invalid CBZ and an ordinary ZIP.
- Add two items to a collection. Open a member and advance. Return, terminate,
  reopen and compare the saved anchor. Repeat with a PDF from Recent.
  Test Files launch with the app terminated and already running.
- Rename an original, suspend and resume, then test deletion and replacement
  using independent copies. Try Locate with wrong bytes before restoring
  identical bytes. Check interrupted preparation, a locked profile, an
  unavailable grant and an interrupted staging directory in disposable tests.
- Confirm the original hashes, SQLite integrity and foreign keys, absence of
  staging paths in locations and an empty staging directory. Keep results
  outside the checkout. Record provider availability
  separately. Omit credentials, personal file names and signing details.
