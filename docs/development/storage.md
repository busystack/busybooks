# Books, collections and reading data

Original PDF, EPUB 2/3, FB2 (raw or ZIP-wrapped), CBZ and CBR files open directly.
Opening, reading, collection membership
and Backup & Restore Reading Data never move them or create managed library copies.
Rendering may stage disposable, verified resources, including a PDF snapshot.
Only explicit desktop Move Book or Export Original Book changes publication files.

On [iPad](ipados-files.md), original paths identify locations for display.
The worker stores private, device-local bookmarks in an additive schema-2
table keyed by the location. Portable backups project only location metadata.
Coordinated read-only staging lives under the private cache and is removed
after inspection. A verified cache never grants access to a missing source.

`reading-data.sqlite` is the sole application database. An owned isolate handles
all SQL, inspection, archives and file operations through a serialized queue.
Every connection explicitly enables and verifies foreign keys before transactions.
WAL and synchronous FULL protect committed data. Application preferences retain
the existing queued, atomic `settings.json` implementation.

Schema 2 adds database collections, indexed unique `(collection_id, book_id)`
memberships, known book locations and typed Recent. Collections have generated
IDs independent of names and paths. Books retain SHA-256 identities and existing
reading/annotation records. An annotation cannot replace a book or change its
owning book. Membership/collection removal leaves books and annotations intact.

The workspace records a Recent visit after accepting a book or collection.
Preparing a file, loading a candidate and refreshing a collection leave visit
history unchanged. Title edits update the existing Recent row on Home and in
search without moving it or restoring an entry the user removed.

Collection rows omit outlines and page labels. The reader can hold full
details for its current book and one candidate during a switch. It releases
the previous details on activation and reloads them from SQLite on a revisit.
Pending annotation drafts have their own lifetime.

## Host filesystem checks

The macOS test host uses Darwin `getattrlist` with no-follow semantics to
check the physical type, device and file ID. Its `statvfs` block count is
32-bit. Exclusive publication and conditional replacement use `renamex_np`
with `RENAME_EXCL` and `RENAME_SWAP` respectively. A rejected exchange retains
the displaced bytes for recovery. Linux continues to use `renameat2` and
Windows uses its handle-based publication API. The [iPad host](ipados-reader.md#darwin-storage)
only replaces app-owned data and keeps document access read-only.

## Worker operations

`ReadingDataStore.execute<T>` takes a sealed `StoreRequest<T>`. Each request
defines its inputs, result and handler together. The operation name is for
diagnostics. Requests and domain results cross the isolate port directly.
The transport checks each reply against the pending request's result type.

The files in `lib/src/library/data/worker/` separate transport, database
lifecycle, catalog, publications, location changes, reading, annotations,
saved search and transfers. They share one database connection and one queue.
Only cancellation signals bypass the queue. Closing the store drains accepted
requests and rejects new ones.

`SaveReading` applies progress and status transitions to the committed book.
`UpdateBook` accepts only a `BookEdit` for properties, publication metadata or
appearance. Requests that affect saved search declare that effect or advance
the revision when a searchable field changes. Reading progress alone leaves
active searches intact.

## Failure recovery

The storage worker sends an operation name, a stable failure kind and any
available native error code. Book failures also carry the path and expected
book ID when known. Diagnostic text can contain SQL or platform details.
Presentation code selects localized messages and actions from the typed
failure, without parsing or displaying the diagnostic.

* Retrying a file open repeats the original identity checks. Opening changed
  contents requires a separate choice.
* A collection check publishes completed batches and resumes at the first
  failed batch. Replacing the collection invalidates outstanding checks.
* Each reader warning belongs to one operation in one session. Position
  recovery writes the latest pending location. Appearance recovery replays
  the rejected choice only while it is still current.
* Backup and export wait for draft writes. If a write fails, the draft stays
  available and the destination is untouched. If preferences fail after a
  restore commits, startup retries the pending preferences independently.

## Saved-library search

Saved-library search reads these records through the same worker. Books searches
stored title, author, series and known filename/location references. Annotations and
Bookmarks search quotations, effective personal notes and source references,
including records for unopened books and missing originals. All Saved Books does
not depend on Recent, collection membership or the active workspace's loaded
annotations. A collection scope uses its actual membership IDs with unique book
and annotation identities, so overlapping collections do not duplicate results.

Search is read-only: it does not prepare publications, verify external files,
record Recent, update reading progress or save drafts. Publication-content search
remains an operation of the current reader; there is no persistent full-text index
or cross-publication text extraction. Empty content queries return before record
enumeration. Nonempty queries use escaped, Unicode-aware case-insensitive literal
matching in Dart, preserving whitespace and original UTF-16 match coordinates.
SQLite supplies bounded identity/membership batches; SQL LIKE and its `%`/`_`
wildcards and ASCII-only case folding do not define the matching contract.

Each search request scans at most 256 records and returns at most 200 matches.
Keyset continuation carries a source revision; mutations to searchable data invalidate
it and require a refresh. Potentially large note records are decoded one at a
time. Result transport contains bounded display excerpts with structured match
parts and lightweight book metadata, while the full source remains in SQLite.
The window session extends results through Show more results and retains a bounded
display window, reporting when earlier results have been omitted from that window.

Protected annotation drafts overlay persisted note text before matching. This
replaces saved-only matches as well as adding unsaved matches, without inserting
or saving anything. Failed, unwritten creations appear once using their protected
source identity; an ordinary edit draft cannot revive a deleted annotation.
Discarding or editing drafts refreshes their search results.

Token-specific search cancellation is independent of preparation, saving, moves
and restore cancellation. Worker mutation revisions notify the search session
even for unloaded sources. Routine progress, appearance, structural metadata saves
and repeated unchanged book metadata do not restart saved-library searches.
Activation rechecks the exact book/annotation identity,
current membership and a digest of its effective source, including draft text;
it cannot substitute a nearby result or similarly named book. Restore advances
the source generation even when it restores identical text. Normal opening and
Locate continue to validate original-file identity through their existing paths.

## Migration and publication loading

The additive migration within `reading-data.sqlite` preserves existing
book/annotation data and turns known book paths into unverified locations.
Historical filesystem-definition records
remain inert; they are never opened, converted, scanned, backed up or replayed.
Unrelated `library.sqlite` files and managed book copies are neither inspected
nor changed; their presence does not affect startup, workspace state or the
interface. External manifests, old profiles and backups are left untouched.
Directories and manifest files are unsupported opening targets.

Collection queries return stored metadata immediately. Accessibility checks run
in batches of at most 64, without inspecting publication content. Selecting a
book verifies its entire content identity. A single-use worker token, bound to
the source instance and final stat, avoids inspecting the same selected file
twice. Only the latest validated FB2 prepared representation is retained temporarily;
plain and wrapped FB2 feed a bounded incremental XML decoder/parser once. EPUB inspection
reads a bounded ZIP directory and required metadata from file-backed input; cache
preparation streams each resource to staging with CRC, size and SHA-256 checks.
Comics retain an owned file-backed staging descriptor. PDF inspection streams
its fingerprint and retains only its header/trailer. Rendering uses a verified, content-addressed
`cache/pdf-v1/<id>/publication.pdf` snapshot. Native hosts receive its
`publicationPath`, while source verification and watching retain the original
path, physical file-instance identity and final size/modification/change times.
The watcher starts before native opening, with an instance-aware fallback poll
that remains active alongside native events. Validation of the original and
expected SHA-256 precedes parsing and preparation, including warm-cache opens. A missing/changed original cannot
be replaced by a cache. Cancellation and a replaced session cannot attach late
preparation results. Interrupted owned staging directories are removed under the
profile lock on startup.

The logical format is independent of the original representation. EPUB 2 remains
`epub`; `.fb2`, `.fb2.zip` and `.fbz` remain `fb2`. Optional `originalSuffix`
metadata plus the verified current path preserves the actual export suffix.
Compressed exports reproduce the complete original ZIP bytes. New format values
are JSON records in schema 2; no SQL migration or historical importer is needed.

Disposable `cache/fb2-v2` and `cache/comic-v2` representations contain controlled
resource indices and SHA-256 physical filenames. EPUB index version 4 and
FB2/comic index version 3 also record resource content digests. Warm validation
checks every digest, the exact physical file set, and format-specific descriptor
closure (EPUB package/manifest/spine, FB2 sections/links/images, comic pages).
A separate index digest detects truncated or edited descriptors. The reader
also verifies each fetched resource with WebCrypto SHA-256, detecting corruption
that occurs after preparation and before resource delivery. Ordinary Retry
forces regeneration; the first renderer cache/parsing failure receives one
automatic forced rebuild before reporting an unreadable publication. Versioned interpretation and
stable logical paths preserve case-distinct archive names on Windows. Preparation
publishes a complete validated directory and writes its index last. FB2-generated
XHTML is rendering preparation, never an authoritative replacement publication.
All original bytes, extracted pages, generated HTML, thumbnails and caches remain
excluded from backup. Source and decompression limits are listed under
[Publication resource budgets](#publication-resource-budgets).

The v2 cache paths regenerate earlier prepared contents/page lists. Cache
descriptor versions are independent of durable locators. Durable
locator versions remain 1; originals, content hashes and existing text
CFI paths are unchanged. Startup also cleans interrupted staging in the old
cache directories.

Known paths are references, including foreign-platform paths. Accessibility is
separate from verified identity. Locate checks the full SHA-256 and updates the
preferred location globally without moving anything or creating a new identity.
Failure to find a path does not establish whether a file was moved or deleted.
PDFs can display a provisional chapter tree and numeric page labels during
startup. The stored outline changes when destination resolution succeeds or
the publication reports an empty tree. An interrupted or failed resolution
preserves the previous snapshot. Page labels update independently after
the renderer finishes reading them.

The annotation service reads stored quotations, notes, locations and structural metadata.
Stored outline records retain optional stable IDs, ordered depths, exact
destinations and publisher labels. Restore validates their types, uniqueness
and bounds, including finite PDF destination rectangles. FB2 anchors carry
`kind:fb2`, `version:1`, a stable section identity/index and CFI. Comic anchors
carry `kind:comic`, `version:1`, the exact logical format, zero-based page index
and hashed logical page identity. Optional within-page position and region
rectangles use normalized oriented intrinsic-image coordinates. Regions require
finite positive geometry wholly within one page; text/format mismatches are
rejected. Bookmark deduplication is page-wide and independent of region notes.
Comic locators admit only their versioned image fields; incompatible PDF/text
fields and unknown keys are rejected before restore writes. Comic ordering
ends within its own branch, so formerly accepted stray PDF fields cannot break
Annotations lists or Markdown export.

Opening the current database also repairs the previously accepted, unused PDF
`point` field on otherwise valid version-1 comic locators. The worker performs
this idempotent repair in one transaction under the profile lock before serving
any requests, including note/color edits or backup. It handles stored annotations,
current positions and outline destinations in batches of 32 candidate rows,
preserving identities, text and image geometry. PDF points, invalid geometry,
other unknown fields and unknown locator versions are unchanged. Incoming
backups still undergo strict validation and receive no such repair. No schema
change or historical database/backup importer is introduced. Every repaired
record passes the full validator before writing; unaffected records remain
byte-identical. A failed write rolls back the entire repair and reopening retries
it. Previous-version fixtures and regeneration requirements are documented in
[reading-data provenance](../../test/fixtures/reading-data/PROVENANCE.md).

Annotation ordering and Markdown references use these semantic locations. This metadata remains
reading data; regenerable page previews are not another persistence authority.

Move Book operates on the displayed physical source path. Its durable
`move_operations` journal belongs to the same database but is excluded from
backup. The worker records intent, stages cross-volume copies, verifies complete
bytes, publishes without overwriting and commits the new location before guarded
source removal. Physical file identity prevents recovery from deleting a
replacement at the old path, even with identical content. Source removal uses an
owned quarantine and verification. Linux directory fsync and Windows
MOVEFILE_WRITE_THROUGH complement durable SQLite journal commits; Windows never
uses MOVEFILE_COPY_ALLOWED. Final verification checks destination bytes, database
location and source absence. Other known copies are preserved.

An interrupted move remains visible on Home with source, destination and stage.
Retry explicitly resumes the journal and rechecks identity. Keep Files stops
recovery only after verifying an accessible original; it preserves originals
and removes only an owned temporary copy. Verified destination
plus retained source is an incomplete move. Recovery preserves changed source or
staging paths. Restore is blocked until pending moves have been resolved; it
never replays operations from an archive.

Backup format 3 is a bounded logical ZIP containing `manifest.json` only. It
includes book metadata/location references, collections/memberships, positions,
appearance, annotations/private notes, Recent and application settings. It
excludes original bytes, known regenerable cover thumbnails, resource caches and
operation journals. Explicitly edited and historical edited cover metadata is
retained. Backup flushes pending notes,
positions and settings and snapshots the worker in a transaction, then publishes
atomically. It succeeds without checking or hashing external books.

Export and restore share the 100,000 combined-record and 128 MiB encoded-manifest
limits. Books, annotations, collections, memberships, locations and Recent all
count. Export validates the complete logical snapshot before publishing; bounded
UTF-8 encoding stops at the byte limit. Rejection leaves the source data and any
previous destination backup intact.

Restore validates the entire typed dataset before committing. IDs, references,
uniqueness, publication-specific anchors, finite/bounded coordinates, supported
types/colors and bounded notes are enforced. Book presentation fields are typed
before publication, including nullable integer timestamps within the supported
nonnegative millisecond range, bounded sanitized cover data URIs and per-book
appearance. Valid optional omissions retain their defaults. Matching book/annotation/collection
and Recent records are replaced; unrelated data stays. Matching memberships
replace their added order; other existing memberships remain. Names never merge
collections. Older backup schemas are rejected without conversion. Incoming
locations become unverified; foreign paths are never created. A committed
settings replay is acknowledged only after settings publication succeeds.

On iPad, the application generates backups and Markdown in private staging
before presenting the [Files copy export picker](https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller/init(forexporting:ascopy:)).
For restore it opens a scoped Files URL, coordinates a bounded copy to private
staging and releases the scope. The worker checks the staged archive before
confirmation and validates it again before committing. The app removes staging
after completion, cancellation or failure. A new process clears any abandoned
transfers the next time it opens the transfer workflow. Foreign book locations
follow the usual **Locate Book** identity check.

Reading appearance's `font` field accepts the existing generic strings and bounded
literal family identities (`{"family":"…"}`); existing named strings normalize
without losing their names. Book validation, settings normalization and backup
restore share that contract. Font availability is runtime resolution state, never
a storage allowlist. No font paths/binaries or preview PNGs enter reading data or
backups. See [typography.md](typography.md) for default/reset and failure behavior.

Reader messages use session-owned, ordered JSON chunks when a logical command
or event exceeds 128 KiB. Frames remain below the native 1 MiB UTF-8 limit; a
logical payload has a 16 MiB UTF-16 limit and fails explicitly above that bound.
Incomplete transfers and native bridge-limit errors cannot acknowledge a flush.
Locations omit passage text; selections and on-demand narration own quotations.
New PDF segment anchors store `length` instead of duplicating text. Legacy
text-bearing PDF anchors remain readable and restorable, including from backups.

## Region anchors

The `region` kind keeps the original normalized comic locator. PDF regions use
versioned page coordinates and a page-box check. Fixed-layout EPUB records hold
the spine identity and intrinsic page size. Illustration records hold a CFI,
a structural occurrence path and normalized image coordinates. FB2 uses its
existing body/section identity for raw and compressed originals. These records
use the same annotation and backup schema. Markdown exports label the coordinate
space for each region.

## Publication resource budgets

These are rejection limits, not total application memory or latency guarantees.
MiB and GiB use powers of 1024. Original identity validation precedes preparation,
including warm-cache opens. The single-use inspection token is bound to the
verified source instance and stat; failed replacement invalidates the old token.

| Resource | Limit |
| --- | --- |
| Original publication | EPUB/PDF 256 MiB; comics 1 GiB; FB2/wrappers 64 MiB, subject to the earlier encoding-dependent XML bound |
| EPUB expansion | 20,000 entries; 1 GiB aggregate |
| EPUB resources | Text/SVG/OPF 4 MiB; navigation/NCX/CSS 1 MiB; raster images 64 MiB; fonts 32 MiB; other resources 8 MiB |
| Comic archive | 20,000 entries; 64 MiB per entry; 4 GiB retained pages/ComicInfo; 128 MiB integrity-checked discarded data |
| Comic images | 1–10,000 pages; 16,000 pixels per side; 32 × 1024 × 1024 decoded pixels per image |
| Comic metadata/index | One ComicInfo of at most 1 MiB; bounded strings; aggregate logical names 4 Mi UTF-16 units; complete descriptor 16 MiB |
| ZIP indexing | Central and local metadata 16 MiB each; encoded names 4 MiB aggregate and 32 KiB per name; actual counts checked before allocation; ZIP64 resolved |
| FB2 XML | 16 Mi UTF-16 units; 100,000 nodes/attributes; depth 128; 256 attributes per element; 64 Ki-unit tags; 1 Mi-unit text tokens, 8 Mi for binary/CDATA; 10,000 sections |
| Plain FB2 encoding preflight | UTF-8 48 MiB plus BOM allowance; UTF-16 32 MiB plus BOM; Windows-1251 16 MiB |
| FB2 binaries | 2,048 resources; 8 MiB encoded base64 per resource; 16 MiB encoded aggregate; decoded image dimensions/pixels bounded |
| FB2 prepared output | 4 MiB per section; 64 MiB aggregate resources; 16 MiB descriptor |
| Comic full-page retention | Two pages after navigation; old/new spreads may coexist while loading; obsolete Blob URLs revoked and pending reads aborted |
| Comic thumbnails | Two tasks; window of twelve; 240 × 320 previews; 32 previews / 8 MiB native cache |

The 1 GiB comic source allowance accommodates larger image publications while
file-backed indexing and streaming avoid retaining the complete decompressed
archive. ZIP resources undergo actual size and CRC checks with backpressure;
ambiguous EOCD signatures fail. FB2 streams into one bounded validated tree
shared by inspection and preparation; wrappers are not buffered or parsed twice.
Malformed optional images/covers do not discard readable FB2 text.

Publication resource limits apply before cache publication and in the reader's
streamed response consumer, before hashing or text decoding. Text/SVG is capped
at 4 MiB, navigation/NCX/CSS at 1 MiB, raster images at 64 MiB and fonts at 32 MiB.
Filename, manifest type and payload checks constrain disguised markup/fonts;
structural checks also bound XML and tolerant HTML before a WebView DOM exists.
Comic caches contain supported pages and at most one bounded ComicInfo file.
Unused entries are integrity-checked into a discard sink, with a separate
128 MiB work budget. Disk preflight accounts for retained bytes and a 64 MiB
reserve; RAR performs a header-only first pass before staging any data.

Windows source and move identity uses GetFileInformationByHandleEx(FileIdInfo):
the full 64-bit volume serial and 128-bit file ID. The attribute/reparse guard
uses FileAttributeTagInfo. Unsupported identity queries fail closed; legacy
64-bit move-journal identities are not accepted as physical-instance proof.


Original locations use filesystem resolution before lookup. Existing files resolve
through directory links, Windows junctions and short names. Missing locations
resolve their nearest existing ancestor and retain the missing name components.
Location comparisons use the ancestor's physical directory identity and name
semantics: Linux names remain case-sensitive, and Windows queries the directory's
case-sensitive flag before ordinal name comparison. Book content still requires
SHA-256 verification; equivalent locations never waive that check.

Original export, Markdown export and backup resolve their actual destination
before staging, protect saved locations (including missing and relocated originals)
and all pending move paths, then repeat the same synchronous guard immediately
before native atomic publication. Generation cannot leave an asynchronous gap
between the final guard and publication. Move selection and journal matching use
the same location policy; cross-volume verification and recovery ownership remain
unchanged. Disposable publication caches and durable reader locators keep their
existing formats.
