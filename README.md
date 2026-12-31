# BusyBooks

A book reader for Linux and Windows.

The [iPadOS development build](docs/development/ipados.md) opens books from
[Files](docs/development/ipados-files.md) and reopens them from Recent or
collections at the saved position. It supports EPUB, FB2, FBZ, FB2.ZIP and
CBZ. PDF needs iPadOS 26.2 or later. The oldest reader runtime tested so
far is 26.7.3. The iPad reading workspace is still undergoing qualification.

## Reading on iPad

- Open the sidebar beside the title to switch between Outline, Annotations,
  supported page previews and the books in your collection. In smaller
  windows the panel covers the page. Close it with the same sidebar button.
  Use the arrows below the book to turn pages. After a jump, the return
  arrow takes you back to the previous passage.
- Tap Search. Use the category above the results to switch from book text
  to chapters, saved items or actions. Choose a scope where available.
  The arrows next to the search field step through occurrences. Close
  Search to resume browsing. You can also search saved notes from Home.
- Use Appearance or View Options to adjust a book. Look under More Actions
  in narrow windows. Text size and typeface affect the publication. Change
  interface text size in iPad settings. Page controls depend on the format.
- Press and hold a word and drag the native selection handles. Tap a colored
  circle below the book to highlight the selection. Use the magnifier to
  search the book or the book icon for English Wiktionary. BusyBooks asks
  before an online lookup. Copy and system Look Up stay in the iPad edit menu.
  If you see the selection handles without the menu, tap the selected word.
- In the reader, choose **Read Aloud** from the three-dot menu at the far
  right of the top toolbar or from the selected-text bar.
  Pause, resume or stop from the playback controls. **Voice and Speed**
  uses installed system voices. Start Read Aloud again after leaving the
  app or an interruption.
- In **Appearance → More Reading Settings**, open **Font family** to search
  and preview installed families available to the reader. Set defaults under
  **Settings → Reading**.
- Use **Settings → Data** to create or restore a portable `.busybooks`
  backup through Files. Use **Export Annotations** in a book's actions
  to save Markdown to Files.
- Tap the bookmark beside Search to mark the current location. To mark part
  of a supported page or image, choose **More Actions → Add Region**, drag
  across the area, check the outline and tap **Save** or **Cancel**. With a
  keyboard, press ⇧⌘R to start, arrows to move, Shift+Arrow to resize, Enter to
  save and Escape to cancel. Tap **Annotations** in the **Region saved**
  message to find the new region. In a reflowable book, the region stays
  within the illustration.
- Tap an annotation or its sidebar row to read a note. Choose **Add Note**
  or tap the pencil (**Edit Note**) in the header. Edits save as you type.
  Tap **OK** to finish editing or **Close** to return to the book. If a save
  fails, use **Retry** or **Discard**. Tap a color circle to change the
  mark. Open **More Actions** in the note for **Delete Note**, which keeps
  the mark, or **Delete Annotation**, which removes the mark and its note.
- Tapping a highlighted link follows the link. Use its margin marker or
  the Annotations sidebar to open the highlight.
- With a keyboard, use ⌘O to open, ⌘F to search and ⌘C to copy a selection.
  Page Up and Page Down navigate the focused publication. Escape closes
  temporary controls or leaves editing.

If an original moves, choose **Locate Book** and select the same file.
BusyBooks stores notes separately from the original. See the
[Files guide](docs/development/ipados-files.md) for recovery details.

## Desktop features

- **Open Book** reads original PDF, EPUB 2/3, FB2, CBZ and CBR files directly.
  FB2 accepts `.fb2`, `.fb2.zip` and `.fbz`; DRM-free `.kepub.epub` uses the EPUB reader.
- **Create Collection** asks for a name and opens a database collection.
- **Open Collection** lists every saved collection, including those outside Recent.
- **Recent** contains books and collections by stable identity.
- **Annotations** navigates highlights, bookmarks and regions in one sidebar.
  Activate a document annotation to view its note and open its contextual editor.
- **Search** uses one header query and temporary results sidebar for Book Text,
  Annotations, Bookmarks, Chapters, Books, Recent and Actions. Saved-book scopes
  use the database, including unopened books and protected note drafts.
- **Move Book** moves the selected original with a recoverable journal;
  **Locate Book** reconnects matching content without moving it.
- **Backup & Restore Reading Data** includes collections and application-owned
  data. Original books and disposable rendering resources are excluded.

A book can belong to multiple collections or none. Positions, annotations and
appearance follow its SHA-256 identity. Collection removal leaves original files
and reading data intact. There are no filesystem collection workspaces or imports.

Highlight selected text to mark it. Use Add Region to select visual content in
PDF, comic pages, fixed-layout EPUB pages and EPUB or FB2 illustrations. The
Annotations sidebar sorts and filters locations without changing document marks.

## Build and run

Use official Flutter **3.50.4** (stable), bundled Dart **3.14.4**, and the
checked-in lockfile. Run `python3 tools/release_metadata.py --toolchain` to
verify the selected SDK and its framework and engine revisions.
Linux build dependencies: clang, CMake, Ninja, pkg-config, shared-mime-info, GTK 3 development
headers, libhandy 1 development headers and WebKitGTK 4.1 development headers.
Local typography also uses PangoCairo/PangoFc 1.48+ and Fontconfig 2.13+ development
libraries (included by the GTK development dependencies on Ubuntu 24.04).
Runtime: GTK 3, libhandy 1, WebKitGTK 4.1, SQLite 3 and bundled Flutter libraries.
Portable Ubuntu installations also need `librsvg2-common` for GTK's SVG icon
loader (minimal installations using `--no-install-recommends` can omit it).
The bundled RAR-only helper is built from pinned UnRAR source; no external
`unrar` command or runtime decoder download is needed. Its redistribution license
and acknowledgements ship under `share/licenses/unrar`.
Install `libspeechd2`, `speech-dispatcher` and an offline voice such as
`speech-dispatcher-espeak-ng` for read-aloud. Use current WebKit security updates.

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
dart format --output=none --set-exit-if-changed lib test tools
flutter analyze --no-fatal-infos
flutter test
dart run tools/storage_probe.dart
dart run tools/cache_probe.dart
dart run tools/annotation_order_probe.dart
node tools/reader_logic_probe.mjs
bash tools/probe_linux_typography.sh
flutter build linux --release
BUSYBOOKS_COMIC_DECODER="$PWD/build/linux/x64/release/bundle/busybooks_comic_archive" dart run tools/format_probe.dart
bash tools/probe_linux_formats.sh
bash tools/probe_linux_format_review.sh
BUSYBOOKS_PROFILE="$(mktemp -d /tmp/busybooks-demo-XXXXXX)" build/linux/x64/release/bundle/busybooks test/fixtures/reflowable.epub
```

Run without a path for Home. Supply a supported book file as a launch argument.
Open saved collections inside BusyBooks. Keep the whole Linux bundle together. `BUSYBOOKS_PROFILE`
must be absolute; omit it to use BusyBooks' own application-support directory.
Use disposable profiles and fixture books for testing. Windows instructions are
in [windows.md](docs/development/windows.md). Linux package inputs are
`tools/package_linux.sh` and `snap/snapcraft.yaml`; neither installs or publishes
an application. Native smoke checks use `tools/probe_linux_engines.sh`.

To register an extracted Linux bundle with the application grid and dock, put
the whole bundle in a stable location and run the helper included in the archive.

```sh
cd "/absolute/path/to/BusyBooks bundle"
python3 tools/install_linux_desktop.py .
```

Launch BusyBooks from the application grid after registration.
This installs the desktop entry and approved icon under `$XDG_DATA_HOME` (normally
`~/.local/share`), with a quoted absolute executable path and file arguments.
It refreshes the desktop database and GTK hicolor icon cache when their tools
are installed, so an older user icon cache does not hide the new artwork.
Rerun it after relocating the bundle. Existing different BusyBooks launchers or
icons are preserved unless `--replace` is explicitly selected. It does not change
default file associations. Snap desktop registration is handled by snapd.

Linux bundles include the unchanged system SQLite runtime and a relative
`lib/libsqlite3.so` alias. The executable resolves that exact name using its
bundle RUNPATH before Flutter starts, so the locked system native asset works
without a host development package, loader environment overrides or changes to
SQLite. Keep the complete bundle together when moving it.

The cross-volume move probe requires two writable directories on different
filesystems. It creates disposable files within them; choose locations suitable
for testing (for example, `/tmp` and `/dev/shm` when they are separate mounts):

```sh
dart run tools/move_volume_probe.dart /path/on/first/filesystem /path/on/second/filesystem
```

See [development tools](tools/README.md) for native checks, fixture generation
and optional memory/performance probes. Keep local qualification runs outside
the checkout. CI stores automated results as job artifacts.

Current data lives in `reading-data.sqlite`; backups contain reading data and
references, excluding original books. Historical `library.sqlite` files and
managed book copies are left untouched and are not inspected. They have no
effect on startup or the interface. Schema migrations apply only to the current
reading-data database. See [storage.md](docs/development/storage.md).

## Development documentation

- [BusyMark revision and reuse map](docs/development/reference.md)
- [Reading workspace controls and native lifecycle](docs/development/reading-workspace.md)
- [Shared typography and local fonts](docs/development/typography.md)
- [Reader engines and content boundary](docs/development/readers.md)
- [Books, database collections, backup and recovery](docs/development/storage.md)
- [Windows development and packaging](docs/development/windows.md)
- [iPadOS setup, supported features and verification](docs/development/ipados.md)
- [Known issues and qualification limits](docs/development/known-issues.md)
- [Third-party sources](NOTICE) and licenses under `assets/reader/vendor` and `native/vendor`
