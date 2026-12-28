import 'dart:async';
import 'dart:io';

import 'package:busybooks/src/annotations/application/annotation_commands.dart';
import 'package:busybooks/src/annotations/application/annotation_drafts.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keymap_controller.dart';
import 'package:busybooks/src/book_workspace/presentation/book_navigation.dart';
import 'package:busybooks/src/library/application/collection_view_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/search/saved_search.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/annotation_store_gate.dart';

void main() {
  late Directory root;
  late _Store db;
  late ProviderContainer scope;
  late WorkspaceController workspace;
  WorkspaceState snapshot() => scope.read(workspaceControllerProvider);
  Future<AvailabilityFailure> nextAvailabilityFailure() {
    final failed = Completer<AvailabilityFailure>();
    scope.listen(
      workspaceControllerProvider.select((s) => s.availabilityFailure),
      (_, next) {
        if (next != null && !failed.isCompleted) failed.complete(next);
      },
    );
    return failed.future;
  }

  final epub = File(p.join('test', 'fixtures', 'reflowable.epub'))
      .resolveSymbolicLinksSync();
  final pdf = File(p.join('test', 'fixtures', 'text.pdf'))
      .resolveSymbolicLinksSync();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('busybooks-state-');
    db = _Store(await ReadingDataStore.open(root.path));
    scope = ProviderContainer(
      overrides: [
        busyBooksRouting,
        readingDataStoreProvider.overrideWithValue(db),
        readerControllerProvider.overrideWith(_ReadyReader.new),
        startupAppSettingsProvider.overrideWithValue(
          StartupAppSettings(
            AppSettings(),
            JsonFileLocalSettingsStore('${root.path}/settings.json'),
          ),
        ),
      ],
    );
    workspace = scope.read(workspaceControllerProvider.notifier);
    await workspace.refresh();
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
    await root.delete(recursive: true);
  });
  test(
    'bookmark removal requires confirmation for saved and pending notes',
    () async {
      final id = (await workspace.openPath(epub)).id;
      final reader = scope.read(readerControllerProvider.notifier);
      await reader.toggleBookmark(note: 'First note');
      final mark = snapshot().annotations.single;
      final edits = scope.read(annotationDraftsProvider.notifier);
      edits.edit(mark, 'New draft');
      expect(
        scope.read(annotationDraftsProvider).drafts[mark.id]?.text,
        'New draft',
      );
      await reader.toggleBookmark();
      expect((await db.execute(LoadAnnotations(id))).single.note, 'First note');
      expect(
        scope.read(annotationDraftsProvider).drafts[mark.id]?.text,
        'New draft',
      );
      await reader.toggleBookmark(confirmRemoval: () async => false);
      await edits.flush();
      expect((await db.execute(LoadAnnotations(id))).single.note, 'New draft');
      await reader.toggleBookmark(confirmRemoval: () async => true);
      expect(snapshot().annotations, isEmpty);
      expect(scope.read(annotationDraftsProvider).drafts, isEmpty);
      expect(await db.execute(LoadAnnotations(id)), isEmpty);
    },
  );
  test(
    'a failed save or a newer edit is not discarded by the toggle',
    () async {
      await workspace.openPath(epub);
      final reader = scope.read(readerControllerProvider.notifier);
      await reader.toggleBookmark();
      final mark = snapshot().annotations.single;
      final drafts = scope.read(annotationDraftsProvider.notifier);
      drafts.edit(mark, 'Not saved');
      db.fail = true;
      await expectLater(
        drafts.save(mark.id),
        throwsA(isA<FileSystemException>()),
      );
      var asked = false;
      await reader.toggleBookmark(
        confirmRemoval: () async {
          asked = true;
          return false;
        },
      );
      expect(asked, isTrue);
      expect(
        scope.read(annotationDraftsProvider).drafts[mark.id]?.text,
        'Not saved',
      );
      db.fail = false;
      await reader.toggleBookmark(
        confirmRemoval: () async {
          drafts.edit(mark, 'Later');
          return true;
        },
      );
      await drafts.flush();
      expect(snapshot().annotations.single.note, 'Later');
    },
  );
  for (final excursion in [false, true]) {
    testWidgets(
      '${excursion ? "Leaving and returning during validation" : "Rejected activation"} preserves the origin route and active book',
      (tester) async {
        late BuildContext context;
        late WidgetRef ref;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MediaQuery(
              data: const MediaQueryData(size: Size(1200, 900)),
              child: Consumer(
                builder: (c, r, _) {
                  context = c;
                  ref = r;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          final b = (await workspace.openPath(pdf)).id;
          final a = (await workspace.openPath(epub)).id;
          final router = scope.read(appRouterProvider);
          router.go('/read/$a');
          final before = router.routeInformationProvider.value.uri;
          expect(snapshot().openedBook!.id, a);
          final accepted = await openReading(
            context,
            ref,
            b,
            validateActivation: () async {
              if (!excursion) return false;
              router.go('/');
              router.go(before.toString());
              return true;
            },
          );
          expect(accepted, isFalse);
          expect(router.routeInformationProvider.value.uri, before);
          expect(snapshot().openedBook!.id, a);
          expect(snapshot().workspace!.id, a);
        });
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  test('late validation can reject a prepared book or collection without replacing the active book', () async {
    final collection = await workspace.prepareCollection('Other');
    final source = await workspace.openPath(epub);
    final target = await workspace.preparePath(pdf);
    final prepared = await workspace.prepareBook(target.books.single);
    final visit = snapshot().recent.single;
    Future<void> expectOnlySource() async {
      expect(snapshot().openedBook!.id, source.id);
      expect(snapshot().workspace!.id, source.id);
      for (final recent in [
        snapshot().recent,
        (await workspace.service.snapshot()).recent,
      ]) {
        expect(recent.single.resourceId, source.id);
        expect(recent.single.opened, visit.opened);
      }
    }

    await expectOnlySource();
    Future<bool> reject() async => false;
    for (final attempt in [
      () => workspace.activateWorkspace(target, validate: reject),
      () => workspace.activateBook(prepared, validate: reject),
      () => workspace.activateWorkspace(target, accept: () => false),
      () => workspace.openCollection(collection.id, validate: reject),
    ]) {
      expect(await attempt(), isFalse);
      await expectOnlySource();
    }
    await workspace.activateBook(prepared);
    expect(snapshot().recent.first.bookId, target.id);
    await workspace.openCollection(collection.id);
    expect(snapshot().recent.first.resourceId, collection.id);
    expect(
      (await workspace.service.snapshot()).recent.first.resourceId,
      collection.id,
    );
  });
  test(
    'metadata and property edits reach Recent search after cache eviction',
    () async {
      final id = (await workspace.openPath(pdf)).id;
      final visit = snapshot().recent.single;
      await workspace.updateBook(
        id,
        PublicationMetadata(title: 'Discovered title'),
      );
      expect(snapshot().recent.single.title, 'Discovered title');
      await workspace.updateBook(
        id,
        const BookProperties(
          title: 'Edited title',
          author: '',
          series: '',
          seriesOrder: 0,
          cover: null,
          coverEdited: false,
        ),
      );
      expect(snapshot().recentTitle(snapshot().recent.single), 'Edited title');
      await workspace.closeWorkspace();
      expect(snapshot().readingData, isEmpty);
      final saved = snapshot().recent.single;
      expect(snapshot().recentTitle(saved), 'Edited title');
      expect(saved.title, 'Edited title');
      expect(saved.opened, visit.opened);
      expect(saved.path, visit.path);
      expect(
        (await workspace.service.snapshot()).recent.single.title,
        saved.title,
      );
      final search = scope.read(bookSearchSessionProvider.notifier);
      await search.open(
        category: BookSearchCategory.recent,
        query: 'Edited title',
      );
      final result =
          scope.read(bookSearchSessionProvider).results.single
              as RecentBookSearchResult;
      expect(result.title, saved.title);
      expect(result.resource.bookId, id);
      await workspace.forgetRecent(saved);
      await workspace.updateBook(id, PublicationMetadata(pages: 42));
      expect(snapshot().recent, isEmpty);
    },
  );
  test(
    'failed search dispatch settles the current query and waiters',
    () async {
      await workspace.openPath(epub);
      final reader = scope.read(readerControllerProvider.notifier);
      reader.search('novel');
      expect(await reader.waitForSearch(), isFalse);
      expect(scope.read(readerControllerProvider).searching, isFalse);
      expect(scope.read(readerControllerProvider).searchStatus, 'error');
    },
  );
  testWidgets('a silent renderer cannot leave a search pending forever', (
    tester,
  ) async {
    await tester.runAsync(() => workspace.openPath(epub));
    final reader =
        scope.read(readerControllerProvider.notifier) as _ReadyReader;
    reader.failSearch = false;
    reader.search('no reply');
    final result = reader.waitForSearch();
    await tester.pump(const Duration(seconds: 61));
    expect(await result, isFalse);
    expect(scope.read(readerControllerProvider).searchStatus, 'error');
  });
  Future<String> backup() async {
    final path = '${root.path}/backup.busybooks';
    await db.execute(CreateBackup(path, preferences: {'theme': 'dark'}));
    return path;
  }

  test('a successful save supersedes a failed restore publication', () async {
    await db.execute(RestoreBackup(await backup()));
    final file = Directory('${root.path}/settings.json');
    final writer = scope.read(startupAppSettingsProvider).store;
    final settings = scope.read(appSettingsControllerProvider.notifier);
    await file.create();
    await expectLater(
      settings.applyRestoredPreferences(db),
      throwsA(isA<FileSystemException>()),
    );
    await file.delete();
    expect(await db.execute(const PendingPreferences()), isNotNull);
    await settings.update({'theme': 'light'});
    await settings.flush();
    expect(await db.execute(const PendingPreferences()), isNull);
    final next = await StartupAppSettings.load(writer, database: db);
    expect(next.settings.data['theme'], 'light');
  });
  test('restart keeps newer edits after a failed acknowledgement and replays a fresh restore', () async {
    final archive = await backup();
    await db.execute(RestoreBackup(archive));
    final writer = scope.read(startupAppSettingsProvider).store;
    final settings = scope.read(appSettingsControllerProvider.notifier);
    db.failAcknowledgement = true;
    await expectLater(settings.applyRestoredPreferences(db), throwsStateError);
    await expectLater(settings.update({'theme': 'light'}), throwsStateError);
    final previous = await db.execute(const PendingPreferences());
    expect(previous!.values['theme'], 'dark');
    db.failAcknowledgement = false;
    final restarted = await StartupAppSettings.load(writer, database: db);
    expect(restarted.settings.data['theme'], 'light');
    expect(await db.execute(const PendingPreferences()), isNull);
    await db.execute(RestoreBackup(archive));
    await db.execute(AcknowledgePreferences(previous.id));
    final next = await StartupAppSettings.load(writer, database: db);
    expect(next.settings.data['theme'], 'dark');
    expect(await db.execute(const PendingPreferences()), isNull);
  });
  test('only explicit null removes the default shortcut', () {
    const open = BusyBooksCommandIds.open;
    final defaults = BusyBooksCommandCatalog.metadata;
    for (final value in [
      null,
      {'key': 'nonnumeric'},
    ]) {
      final parsed = AppSettings({
        'shortcuts': {open: value},
      });
      expect(
        effectiveCommandRegistry(
          defaults,
          parsed.shortcutOverrides,
        ).activators(open),
        value == null ? isEmpty : isNotEmpty,
      );
    }
  });
  test(
    'Book search verifies an accessible secondary location on activation',
    () async {
      final preferred = p.join(
        await root.resolveSymbolicLinks(),
        'preferred.epub',
      );
      final copy = await File(epub).copy(preferred);
      final first = await workspace.openPath(epub);
      await workspace.openPath(copy.path);
      await copy.delete();
      final saved = await workspace.loadBook(first.id);
      expect(saved.path, epub);
      final search = SavedSearch(
        BookSearchCategory.books,
        saved.title,
        const BookSearchScope.all(),
        const [],
      );
      final result = await db.execute(SearchRecords(search));
      final hit = result.results.single.book;
      expect(hit.id, saved.id);
      expect(hit.path, preferred);
      final prepared = await workspace.prepareBook(hit);
      expect(prepared.id, saved.id);
      expect(prepared.path, epub);
      expect(
        await db.execute(
          ValidateSearchResult(
            search,
            hit.id,
            sourceDigest: result.results.single.sourceDigest,
          ),
        ),
        isTrue,
      );
    },
  );
  const passage = {
    'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
    'text': 'word',
  };
  test('highlight is committed independently of the last-used color', () async {
    final id = (await workspace.openPath(epub)).id;
    final reader = scope.read(readerControllerProvider.notifier);
    await Directory('${root.path}/settings.json').create();
    await reader.highlight(color: 'blue', passage: passage);
    expect(scope.read(annotationDraftsProvider).drafts, isEmpty);
    expect((await db.execute(LoadAnnotations(id))).single.color.name, 'blue');
  });
  test(
    'changing a color preserves an unsaved note and its discard baseline',
    () async {
      final bookId = (await workspace.openPath(epub)).id;
      final reader = scope.read(readerControllerProvider.notifier);
      await reader.highlight(passage: passage, note: 'Saved');
      final item = snapshot().annotations.single;
      final drafts = scope.read(annotationDraftsProvider.notifier);
      final commands = scope.read(annotationCommandsProvider);
      drafts.edit(item, 'Unsaved');
      await commands.highlight(
        bookId,
        item.anchor,
        existing: item,
        color: 'green',
      );
      expect(snapshot().annotations.single.color, AnnotationColor.green);
      expect(snapshot().annotations.single.note, 'Saved');
      expect(
        scope.read(annotationDraftsProvider).drafts[item.id]!.text,
        'Unsaved',
      );
      await drafts.discard(item.id, confirm: () async => true);
      final row = (await db.execute(LoadAnnotations(bookId))).single;
      expect(row.color.name, 'green');
      expect(row.note, 'Saved');
    },
  );
  test(
    'recoloring a failed creation saves its original ID and pending note once',
    () async {
      final bookId = (await workspace.openPath(epub)).id;
      final reader = scope.read(readerControllerProvider.notifier);
      final commands = scope.read(annotationCommandsProvider);
      db.failPut = true;
      await expectLater(
        reader.highlight(passage: passage),
        throwsA(isA<FileSystemException>()),
      );
      final item = scope.read(annotationDraftsProvider).sources.values.single;
      scope.read(annotationDraftsProvider.notifier).edit(item, 'Pending');
      db.failPut = false;
      await expectLater(
        commands.changeColor(item, 'invalid'),
        throwsArgumentError,
      );
      expect(db.successfulPuts, isEmpty);
      await commands.changeColor(item, 'pink');
      expect(db.successfulPuts, hasLength(1));
      expect(scope.read(annotationDraftsProvider).drafts, isEmpty);
      final row = (await db.execute(LoadAnnotations(bookId))).single;
      expect(row.id, item.id);
      expect(row.note, 'Pending');
      expect(row.color.name, 'pink');
    },
  );
  test(
    'failed highlight insertion remains retryable without duplicates',
    () async {
      final id = (await workspace.openPath(epub)).id;
      final reader = scope.read(readerControllerProvider.notifier);
      db.failPut = true;
      await expectLater(
        reader.highlight(passage: passage, note: 'Remember'),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        scope.read(annotationDraftsProvider).drafts.values.single.text,
        'Remember',
      );
      db.failPut = false;
      await scope.read(annotationDraftsProvider.notifier).flush();
      expect((await db.execute(LoadAnnotations(id))).single.note, 'Remember');
    },
  );
  test('repeating Highlight reuses a failed draft even if anchor key order changes', () async {
    final bookId = (await workspace.openPath(epub)).id;
    final reader = scope.read(readerControllerProvider.notifier);
    db.failPut = true;
    await expectLater(
      reader.highlight(passage: passage),
      throwsA(isA<FileSystemException>()),
    );
    final item = scope.read(annotationDraftsProvider).sources.values.single;
    final drafts = scope.read(annotationDraftsProvider.notifier);
    drafts.edit(item, 'Newer note');
    db.failPut = false;
    await reader.highlight(
      passage: {
        ...passage,
        'anchor': {'index': 0, 'cfi': item.anchor['cfi']},
      },
    );
    await drafts.flush();
    final row = (await db.execute(LoadAnnotations(bookId))).single;
    expect(row.id, item.id);
    expect(row.note, 'Newer note');
    expect(db.successfulPuts, hasLength(1));
  });
  for (final remove in [true, false]) {
    test(
      'queued ${remove ? "removal" : "addition"} cannot edit either collection after a switch',
      () async {
        final shared = await File(pdf).copy('${root.path}/shared.pdf');
        await workspace.createCollection('First');
        await workspace.addBooks([shared.path]);
        final first = snapshot().workspace!;
        final second = await workspace.service.createCollection('Second');
        final target = (await workspace.service.addBooks(second, [
          shared.path,
        ])).workspace;
        final validating = Completer<void>(), proceed = Completer<bool>();
        final switching = workspace.activateWorkspace(
          target,
          validate: () {
            validating.complete();
            return proceed.future;
          },
        );
        await validating.future;
        expect(snapshot().collectionId, first.id);
        final edit = remove
            ? workspace.removeBook(snapshot().books.single)
            : workspace.addBooks([epub]).then((results) {
                expect(results.single.status, ImportStatus.cancelled);
              });
        proceed.complete(true);
        expect(await switching, isTrue);
        await edit;
        expect(snapshot().collectionId, second.id);
        expect(snapshot().books.single.id, first.books.single.id);
        for (final id in [first.id, second.id]) {
          final saved = await workspace.service.openCollection(
            id,
            recordRecent: false,
          );
          expect(saved.books.single.id, first.books.single.id);
        }
        expect(await shared.exists(), isTrue);
      },
    );
  }

  test(
    'a stale picker or confirmation cannot edit either collection',
    () async {
      await workspace.createCollection('First');
      await workspace.addBooks([pdf]);
      final first = snapshot().workspace!;
      await workspace.createCollection('Second');
      await workspace.addBooks([pdf]);
      final second = snapshot().workspace!;
      db.calls.clear();
      final loadingChanges = <bool>[];
      scope.listen(
        workspaceControllerProvider.select((s) => s.loading),
        (_, loading) => loadingChanges.add(loading),
      );
      await workspace.removeBook(first.books.single, collectionId: first.id);
      final results = await workspace.addBooks([
        epub,
        pdf,
      ], collectionId: first.id);
      expect(results.map((r) => r.path), [epub, pdf]);
      expect(
        results.map((r) => r.status),
        everyElement(ImportStatus.cancelled),
      );
      await workspace.renameCollection(first.id, 'Stale');
      await workspace.deleteCollection(first.id);
      expect(snapshot().workspace, same(second));
      expect(loadingChanges, isEmpty);
      expect(db.calls, isEmpty);
      final closing = workspace.closeWorkspace();
      final removal = workspace.removeBook(second.books.single);
      final addition = workspace.addBooks([epub]);
      await closing;
      await removal;
      expect((await addition).single.status, ImportStatus.cancelled);
      expect(snapshot().workspace, isNull);
      expect(snapshot().error, isNull);
      final saved = await workspace.service.openCollection(
        second.id,
        recordRecent: false,
      );
      expect(saved.books.single.id, second.books.single.id);
    },
  );

  test('Remove refreshes the Open Collection count', () async {
    await workspace.createCollection('Count');
    await workspace.addBooks([epub]);
    final member = snapshot().books.single;
    await workspace.removeBook(member);
    expect(snapshot().books, isEmpty);
    expect(snapshot().collections.single.count, 0);
    expect((await db.execute(const ListCollections())).single.count, 0);
  });
  test('Add Books reports an initial availability failure and retries the committed member', () async {
    await workspace.createCollection('Shelf');
    final collection = snapshot().collectionId!;
    db.availability = (_) async =>
        throw StateError('Injected availability failure');
    final failed = nextAvailabilityFailure();
    // This background operation must report through state. An uncaught
    // asynchronous exception is also a test failure in the normal test zone.
    await workspace.addBooks([pdf]);
    final failure = await failed.timeout(const Duration(seconds: 5));
    expect(failure.kind, FailureKind.unexpected);
    expect(failure.collectionId, collection);
    expect(failure.start, 0);
    expect(snapshot().error, isNull);
    final id = snapshot().books.single.id;
    db.availability = null;
    await workspace.retryAvailability(failure);
    expect(snapshot().availabilityFailure, isNull);
    expect(snapshot().books.single.id, id);
    expect(snapshot().books.single.available, isTrue);
    expect(snapshot().books.single.path, pdf);
    expect(
      (await workspace.service.openCollection(
        collection,
        recordRecent: false,
      )).books.single.id,
      id,
    );
  });

  test('a failed availability batch preserves progress and resumes at the failed batch', () async {
    final shelf = await workspace.prepareCollection('Batch retry');
    final starts = <String>[];
    db.availability = (ids) async {
      starts.add(ids.first);
      if (starts.length == 3) throw const FileSystemException('private path');
      return {
        for (final id in ids)
          id: BookSource(
            '/$id.pdf',
            status: id == '0'
                ? BookAvailability.missing
                : BookAvailability.available,
          ),
      };
    };
    final failed = nextAvailabilityFailure();
    await workspace.activateWorkspace(
      Workspace({
        'id': shelf.id,
        'kind': 'collection',
        'books': [
          for (var i = 0; i < 130; i++) {'id': '$i', 'format': 'pdf'},
        ],
      }),
    );
    final failure = await failed.timeout(const Duration(seconds: 5));
    expect(failure.kind, FailureKind.storage);
    expect(failure.collectionId, shelf.id);
    expect(failure.start, 128);
    expect(snapshot().bookById('0')!.source.status, BookAvailability.missing);
    expect(snapshot().bookById('127')!.available, isTrue);
    expect(
      snapshot().bookById('128')!.source.status,
      BookAvailability.unverified,
    );
    await workspace.retryAvailability(failure);
    expect(snapshot().availabilityFailure, isNull);
    expect(snapshot().bookById('129')!.available, isTrue);
    await workspace.retryAvailability(failure);
    expect(starts, ['0', '64', '128', '128']);
  });

  test(
    'late availability errors cannot attach to a replacement collection',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      db.availability = (ids) async {
        entered.complete();
        await release.future;
        throw StateError('old failure');
      };
      await workspace.createCollection('First');
      await workspace.addBooks([pdf]);
      await entered.future;
      await workspace.createCollection('Second');
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(snapshot().workspace!.name, 'Second');
      expect(snapshot().availabilityFailure, isNull);
      expect(snapshot().error, isNull);
    },
  );

  test('canceling Add Books still publishes committed memberships', () async {
    await workspace.createCollection('Cancel');
    final listener = workspace.service.progress.listen((progress) {
      if (progress.done == 1) workspace.cancel();
    });
    try {
      final results = await workspace.addBooks([epub, pdf, epub, pdf]);
      expect(results.first.status, ImportStatus.added);
      expect(results, hasLength(4));
      expect(results.last.status, ImportStatus.cancelled);
      final count = (await db.execute(const ListCollections())).single.count;
      expect(count, greaterThan(0));
      expect(snapshot().books, hasLength(count));
      expect(snapshot().collections.single.count, count);
    } finally {
      await listener.cancel();
    }
  });
  test('metadata updates preserve the resolved path', () async {
    final second = await File(epub).copy('${root.path}/duplicate.epub');
    await workspace.createCollection('Fallback');
    await workspace.addBooks([epub, second.path]);
    await second.delete();
    final book = await workspace.loadBook(snapshot().books.single.id);
    expect(book.path, epub);
    await workspace.setReadingStatus(book.id, ReadingStatus.finished);
    final cached = snapshot().books.single;
    expect(cached.available, isTrue);
    expect(cached.path, epub);
    expect((await workspace.prepareBook(cached)).path, epub);
  });
  for (final fromCollection in [false, true]) {
    test(
      'activation uses the position saved after preparation (collection: $fromCollection)',
      () async {
        final first = await workspace.openPath(epub);
        if (fromCollection) {
          await workspace.createCollection('Books');
          await workspace.addBooks([epub]);
          await workspace.loadBook(first.id, activate: true);
        }
        final copy = await File(epub).copy('${root.path}/second.epub');
        final next = fromCollection
            ? null
            : await workspace.preparePath(copy.path);
        final prepared =
            next?.books.single ??
            await workspace.prepareBook(snapshot().books.single);
        // reader.close flushes the old reader after validating the new source.
        await workspace.savePosition(
          first.id,
          ReadingPosition(anchor: passage['anchor'] as Map, progress: 0.4),
        );
        if (next != null) {
          await workspace.activateWorkspace(next);
        } else {
          await workspace.activateBook(prepared);
        }
        final current = snapshot().bookById(first.id)!;
        expect(current.anchor, passage['anchor']);
        expect(current.path, prepared.path);
        expect(current.source.validationToken, prepared.source.validationToken);
        expect(snapshot().openedBook!.progress, 0.4);
        expect(snapshot().workspace!.isBook, !fromCollection);
        expect((await db.execute(LoadBook(first.id))).progress, 0.4);
      },
    );
  }
  test(
    'closing clears cached records and reopening reloads stored notes',
    () async {
      final first = await workspace.openPath(epub);
      await workspace.saveAnnotation(sampleAnnotation(first.id));
      await workspace.openPath(pdf);
      await workspace.closeWorkspace();
      expect(snapshot().readingData, isEmpty);
      expect(snapshot().annotations, isEmpty);
      await workspace.openPath(epub);
      expect(snapshot().annotations.single.note.length, 100000);
    },
  );
  test(
    'switching collections releases old members and reloads notes by ID',
    () async {
      await workspace.createCollection('First');
      await workspace.addBooks([epub]);
      final first = snapshot().workspace!.id;
      final member = snapshot().books.single;
      await workspace.loadBook(member.id, activate: true);
      await workspace.saveAnnotation(sampleAnnotation(member.id));
      await workspace.createCollection('Second');
      await workspace.addBooks([pdf]);
      expect(snapshot().readingData.keys, [snapshot().books.single.id]);
      expect(snapshot().bookById(member.id), isNull);
      expect(snapshot().annotations, isEmpty);
      await workspace.openCollection(first);
      await workspace.loadBook(member.id, activate: true);
      expect(
        snapshot().annotations.single.note,
        sampleAnnotation(member.id).note,
      );
    },
  );

  test('position saves share the collection index and preserve earlier snapshots', () async {
    await workspace.createCollection('Shelf');
    await workspace.addBooks([pdf, epub]);
    final first = snapshot().books.firstWhere((book) => book.format == 'pdf');
    final second = snapshot().books.firstWhere((book) => book.format == 'epub');
    await workspace.openBook(first);
    Future<void> save(double offset) => workspace.savePosition(
      first.id,
      ReadingPosition(anchor: {'page': 0, 'y': offset}, progress: offset),
    );
    await save(0.2);
    final before = snapshot().readingData;
    await save(0.7);
    final after = snapshot().readingData;
    expect(after.keys, same(before.keys));
    expect(after[second.id], same(before[second.id]));
    expect(before[first.id]!.progress, 0.2);
    expect(after[first.id]!.progress, 0.7);
    expect(snapshot().openedBook!.reading, same(after[first.id]!.reading));
    expect(() => after.remove(first.id), throwsUnsupportedError);

    // The last update can arrive between staging and activating another member.
    await workspace.loadBook(second.id);
    await save(0.8);
    workspace.activateLoadedBook(second.id);
    await workspace.markReading(second.id);
    expect(snapshot().bookById(first.id)!.progress, 0.8);
    expect(
      snapshot().bookById(second.id)!.reading.status,
      ReadingStatus.reading,
    );
    expect(
      snapshot().books.map((b) => b.id),
      containsAll([first.id, second.id]),
    );
    expect(after[first.id]!.progress, 0.7);
  });

  test('a collection keeps its sorted snapshot through scrolling, selection and note edits', () async {
    await workspace.createCollection('Shelf');
    await workspace.addBooks([epub, pdf]);
    final shelf = snapshot().workspace!.id;
    final member = snapshot().books.firstWhere((b) => b.format == 'epub');
    await workspace.loadBook(member.id, activate: true);
    final view = scope.read(collectionViewProvider(shelf).notifier);
    final books = scope.listen(
      visibleCollectionBooksProvider(shelf),
      (_, _) {},
    );
    final before = books.read();
    view.update(scrollOffset: 40, selectedBook: member.id);
    await workspace.saveAnnotation(sampleAnnotation(member.id));
    expect(books.read(), same(before));
    view.update(filter: 'finished');
    expect(books.read(), isEmpty);
    await workspace.setReadingStatus(member.id, ReadingStatus.finished);
    expect(books.read().single.id, member.id);
    books.close();
  });

  test('an oversized settings file is preserved before replacement', () async {
    const filename = 'settings.json';
    final path = p.join(root.path, filename);
    final settings = JsonFileLocalSettingsStore(path);
    await File(path).writeAsString(' ' * (4194304 + 1));
    final startup = await StartupAppSettings.load(settings);
    expect(startup.error, isA<FormatException>());
    await settings.save(startup.settings.data);
    expect(
      root
          .listSync()
          .where((f) => p.basename(f.path).startsWith('$filename.damaged-'))
          .single
          .statSync()
          .size,
      4194304 + 1,
    );
    expect(File(path).lengthSync(), lessThan(4194304));
  });
  test(
    'failed Read Aloud dispatch releases the response subscription',
    () async {
      await workspace.openPath(epub);
      final reader = scope.read(readerControllerProvider.notifier);
      expect(reader.events.hasListener, isFalse);
      await scope.read(narrationControllerProvider.notifier).start();
      expect(
        scope.read(narrationControllerProvider).error,
        contains('dispatch'),
      );
      expect(reader.events.hasListener, isFalse);
    },
  );
}

class _Store extends AnnotationStoreGate {
  _Store(super.inner);
  Future<Map<String, BookSource>> Function(List<String>)? availability;
  bool failAcknowledgement = false;
  @override
  Future<T> execute<T>(StoreRequest<T> request) async {
    if (request case CheckAvailability(:final ids) when availability != null) {
      return await availability!(ids) as T;
    }
    if (failAcknowledgement && request is AcknowledgePreferences) {
      throw StateError('acknowledgement failed');
    }
    return super.execute(request);
  }
}

ReadingAnnotation sampleAnnotation(String id) => ReadingAnnotation({
  'id': 'annotation-demo',
  'bookId': id,
  'annotationKind': 'highlight',
  'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
  'text': 'A',
  'note': 'x' * 100000,
  'reference': 'Chapter 1',
  'color': 'yellow',
  'created': 1,
});

// Isolate app behavior from renderer timing, while using the real storage worker.
class _ReadyReader extends ReaderController {
  bool failSearch = true;
  @override
  ReaderState build() {
    ref.onDispose(() => unawaited(events.close()));
    return ReaderState(
      bookId: ref.read(workspaceControllerProvider).openedBook?.id,
      ready: true,
      surfaceVisible: true,
    ).copy(
      location: const {
        'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
      },
    );
  }

  @override
  bool get canSearch => true;
  @override
  Future<void> send(
    String action, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (action == 'search' && failSearch || action == 'passage') {
      throw StateError('dispatch failed');
    }
  }
}
