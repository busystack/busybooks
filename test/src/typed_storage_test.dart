import 'dart:io';

import 'package:busybooks/src/annotations/application/annotation_drafts.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:busybooks/src/workspace/workspace_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('book and annotation snapshots own deeply immutable locations', () {
    final box = [1, 2, 3, 4];
    final anchor = {
      'page': 2,
      'segments': [
        {
          'boxes': [box],
        },
      ],
    };
    final labels = ['i', 'ii'];
    final outline = [
      {'id': 'intro', 'anchor': anchor},
    ];
    final row = {
      'id': 'book',
      'format': 'pdf',
      'title': 'Original',
      'anchor': anchor,
      'pageLabels': labels,
      'outline': outline,
      'appearance': {'size': 24},
    };
    final book = Book(row);
    final item = ReadingAnnotation.create(
      id: 'note',
      bookId: book.id,
      kind: AnnotationKind.highlight,
      anchor: anchor,
      created: 1,
    );
    final position = ReadingPosition(anchor: anchor, progress: .5);
    row['title'] = 'Changed';
    box[0] = 9;
    labels.clear();
    outline.clear();
    expect(book.title, 'Original');
    expect(book.source.status, BookAvailability.unverified);
    expect(book.available, isFalse);
    expect(book.details.pageLabels, ['i', 'ii']);
    for (final location in [
      book.anchor!,
      book.details.outline!.single['anchor'],
      item.anchor,
      position.anchor,
      item.toJson()['anchor'],
    ]) {
      final coordinates = location['segments'].single['boxes'].single as List;
      expect(coordinates.first, 1);
      expect(() => coordinates[0] = 2, throwsUnsupportedError);
      expect(() => location['page'] = 3, throwsUnsupportedError);
    }
    expect(() => book.appearance!['size'] = 30, throwsUnsupportedError);
    expect(() => book.details.outline!.clear(), throwsUnsupportedError);
    expect(() => book.details.pageLabels.add('iii'), throwsUnsupportedError);
    final edited = ReadingAnnotation.withNote(item, 'New');
    expect(edited.anchor, same(item.anchor));
    expect(item.note, isEmpty);
    expect(edited.note, 'New');
  });

  test('annotation kinds and colors keep their stored names', () {
    for (final kind in AnnotationKind.values) {
      for (final color in AnnotationColor.values) {
        final row = ReadingAnnotation.create(
          id: 'note',
          bookId: 'owner',
          kind: kind,
          color: color,
          anchor: {'page': 0},
          created: 1,
        ).toJson();
        expect(row['annotationKind'], kind.name);
        expect(row['color'], color.name);
        final item = ReadingAnnotation(row);
        expect(item.kind, kind);
        expect(item.color, color);
        expect(
          () => ReadingAnnotation({...row, 'color': 'invalid'}),
          throwsArgumentError,
        );
      }
    }
  });

  test('workspace snapshots retain membership and isolate mutable inputs', () {
    final member = {'id': 'a', 'format': 'epub', 'membershipOrder': 7};
    final rows = [member];
    final shelf = Workspace({
      'id': 'shelf',
      'kind': 'collection',
      'name': 'Shelf',
      'books': rows,
    });
    final cached = Book({...member, 'title': 'Edited', 'membershipOrder': 42});
    final cache = {'a': cached};
    final state = WorkspaceState(workspace: shelf, readingData: cache);
    cache.clear();
    rows.clear();
    member['membershipOrder'] = 100;
    expect(state.books.single.title, 'Edited');
    expect(state.books.single.membershipOrder, 7);
    expect(cached.membershipOrder, 42);
    expect(() => state.readingData.clear(), throwsUnsupportedError);
    expect(() => state.workspace!.books.clear(), throwsUnsupportedError);
    expect(() => state.books.clear(), throwsUnsupportedError);
    expect(state.copy(loading: true).annotations, same(state.annotations));
    expect(
      () => Workspace({
        'kind': 'book',
        'id': 'unrelated',
        'books': [member],
      }),
      throwsFormatException,
    );
  });

  test(
    'settings and draft snapshots cannot be edited behind the controller',
    () {
      final scope = ProviderContainer.test();
      final binding = {'key': 'a'};
      final settings = AppSettings({
        'shortcuts': {'test': binding},
      });
      binding.clear();
      expect(settings.data['shortcuts']['test']['key'], 'a');
      expect(() => settings.data['shortcuts'].clear(), throwsUnsupportedError);
      final item = ReadingAnnotation.create(
        id: 'n',
        bookId: 'a',
        kind: AnnotationKind.bookmark,
        anchor: {'page': 0},
        created: 1,
      );
      final drafts = scope.read(annotationDraftsProvider.notifier);
      drafts.create(item, 'First');
      final before = scope.read(annotationDraftsProvider);
      drafts.edit(item, 'Second');
      expect(before.effectiveNote(item), 'First');
      expect(() => before.drafts.clear(), throwsUnsupportedError);
      expect(() => before.sources.remove(item.id), throwsUnsupportedError);
      expect(() => before.saving.add(item.id), throwsUnsupportedError);
    },
  );

  group('typed worker operations', () {
    late Directory root;
    late ReadingDataStore store;
    late ProviderContainer scope;
    late WorkspaceController workspace;
    late String id;
    Book current() => scope.read(workspaceControllerProvider).openedBook!;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('busybooks-typed-');
      store = await ReadingDataStore.open(root.path);
      scope = ProviderContainer(
        overrides: [readingDataStoreProvider.overrideWithValue(store)],
      );
      workspace = scope.read(workspaceControllerProvider.notifier);
      id = (await workspace.openPath(
        File('test/fixtures/text.pdf').absolute.path,
      )).id;
    });
    tearDown(() async {
      scope.dispose();
      await store.close();
      await root.delete(recursive: true);
    });

    test(
      'queued writes, failures and reads complete in order before shutdown',
      () async {
        final position = ReadingPosition(anchor: {'page': 0}, progress: .42);
        final Future<ReadingProgress> saved = store.execute(
          SaveReading.position(id, position, at: 123),
        );
        final failed = expectLater(
          store.execute(const LoadBook('missing')),
          throwsA(
            isA<OperationFailure>()
                .having((e) => e.operation, 'operation', 'book')
                .having((e) => e.kind, 'kind', FailureKind.invalidData),
          ),
        );
        final Future<Book> loaded = store.execute(LoadBook(id));
        final closing = store.close();
        expect(store.close(), same(closing));
        await expectLater(
          store.execute(const LoadSnapshot()),
          throwsA(
            isA<OperationFailure>().having(
              (e) => e.kind,
              'kind',
              FailureKind.storage,
            ),
          ),
        );
        expect((await saved).read, 123);
        await failed;
        expect((await loaded).progress, .42);
        await closing;
        store = await ReadingDataStore.open(root.path);
        expect((await store.execute(LoadBook(id))).progress, .42);
      },
    );

    test('requests snapshot their inputs before submission', () async {
      final ids = [id];
      final availability = CheckAvailability(ids);
      ids.clear();
      expect(() => availability.ids.clear(), throwsUnsupportedError);
      final sources = await store.execute(availability);
      expect(sources[id]!.path, current().path);
      expect(sources.clear, throwsUnsupportedError);

      final reading = {'size': 24};
      final backup = CreateBackup('backup', preferences: {'reading': reading});
      reading.clear();
      expect(backup.preferences['reading']['size'], 24);
      expect(
        () => backup.preferences['reading'].clear(),
        throwsUnsupportedError,
      );
    });

    test('the worker preserves typed opening failures for individual and batch imports', () async {
      final directory = await root.resolveSymbolicLinks();
      final misleading = await File(p.join('test', 'fixtures', 'damaged.pdf'))
          .copy(p.join(directory, 'encrypted resource limit cancelled.pdf'));
      final rejected = {
        misleading.path: FailureKind.damaged,
        await File(p.join('test', 'fixtures', 'protected.epub'))
                .resolveSymbolicLinks():
            FailureKind.protected,
        await File(p.join('test', 'fixtures', 'formats', 'comic-animated.cbz'))
                .resolveSymbolicLinks():
            FailureKind.unsupported,
        await File(
          p.join('test', 'fixtures', 'formats', 'comic-dimensions.cbz'),
        ).resolveSymbolicLinks(): FailureKind.limit,
        p.join(directory, 'absent.pdf'): FailureKind.missing,
      };
      for (final entry in rejected.entries) {
        await expectLater(
          workspace.preparePath(entry.key),
          throwsA(
            isA<WorkspaceException>()
                .having((e) => e.kind, 'kind', entry.value)
                .having((e) => e.path, 'path', entry.key),
          ),
        );
      }
      await workspace.createCollection('Batch');
      final results = await workspace.addBooks(rejected.keys.toList());
      expect(results.map((result) => result.failure), rejected.values);
      expect(
        results.every((result) => result.status == ImportStatus.failed),
        isTrue,
      );
    });

    test(
      'partial PDF appearance keeps PDF defaults through backup and restore',
      () async {
        await store.execute(UpdateBook(id, BookAppearance({'rotation': 90})));
        final path = '${root.path}/profile.busybooks';
        await store.execute(
          CreateBackup(
            path,
            preferences: {
              'pdfReading': {'color': 'sepia'},
              'comicReading': {'spread': true},
            },
          ),
        );
        await store.execute(UpdateBook(id, BookAppearance(null)));
        final restored = await store.execute(RestoreBackup(path));
        final book = await store.execute(LoadBook(id));
        expect(book.appearance!['rotation'], 90);
        expect(book.appearance!['flow'], 'scrolled');
        expect(book.appearance!['zoom'], 'fit-width');
        expect(restored.values['pdfReading']['color'], 'sepia');
        expect(restored.values['pdfReading']['zoom'], 'fit-width');
        expect(restored.values['comicReading']['direction'], 'auto');
      },
    );

    test('reading writes preserve newer status, source, and outline without returning the book', () async {
      final source = current().source;
      final outline = <Map<String, dynamic>>[
        {
          'id': 'start',
          'label': 'Start',
          'anchor': {'page': 0},
        },
      ];
      final update = workspace.updateBook(
        id,
        PublicationMetadata(outline: outline),
      );
      outline.single['label'] = 'Changed before the write';
      await update;
      final before = current();
      expect(before.source, same(source));
      expect(before.details.outline!.single['label'], 'Start');
      final revision = store.searchRevision;
      final anchor = {'page': 0, 'y': .42};
      final finished = workspace.setReadingStatus(id, ReadingStatus.finished);
      final saving = workspace.savePosition(
        id,
        ReadingPosition(anchor: anchor, progress: .42, reference: 'Page 1'),
      );
      anchor['y'] = .85;
      await Future.wait([finished, saving]);
      expect(current().details, same(before.details));
      expect(current().source, same(source));
      expect(current().reading.status, ReadingStatus.finished);
      expect(current().anchor!['y'], .42);
      expect(current().progress, .42);
      expect(before.anchor, isNull);
      expect(store.searchRevision, revision);
      final saved = await WorkspaceService(store).loadBook(id);
      expect(saved.reading.reference, 'Page 1');
      expect(saved.reading.status, ReadingStatus.finished);
      expect(saved.anchor, current().anchor);
      // Check the actual isolate payload as well as the public result.
      final reply = await store.execute(
        SaveReading.status(id, ReadingStatus.unread),
      );
      expect(reply.status, ReadingStatus.unread);
      expect(reply.anchor, current().anchor);
      final locations = await store.execute(CheckAvailability([id]));
      expect(locations.keys, [id]);
      expect(locations[id]!.status, BookAvailability.available);
      expect(locations[id]!.path, current().path);
    });

    test(
      'late PDF discovery cannot replace user edits or revive a removed cover',
      () async {
        final source = current().source;
        await workspace.updateBook(
          id,
          const BookProperties(
            title: 'My title',
            author: 'My author',
            series: 'Books',
            seriesOrder: 2,
            cover: null,
            coverEdited: true,
          ),
        );
        final revision = store.searchRevision;
        await workspace.updateBook(
          id,
          PublicationMetadata(
            pdfValidated: true,
            title: 'Old title',
            author: 'Old author',
            cover: 'obsolete',
            pages: 12,
            labels: ['i', 'ii'],
          ),
        );
        expect(store.searchRevision, revision);
        final saved = await WorkspaceService(store).loadBook(id);
        expect(saved.title, 'My title');
        expect(saved.author, 'My author');
        expect(saved.cover, isNull);
        expect(saved.details.coverEdited, isTrue);
        expect(saved.details.pages, 12);
        expect(saved.details.engineValidated, isTrue);
        expect(current().source, same(source));
        await workspace.updateBook(id, BookAppearance({'size': 27}));
        expect(current().appearance!['size'], 27);
        await workspace.updateBook(id, BookAppearance(null));
        expect(current().appearance, isNull);
        expect(current().title, 'My title');
      },
    );

    test(
      'reading and completion transitions round trip through the worker',
      () async {
        await workspace.markReading(id);
        expect(current().reading.status, ReadingStatus.reading);
        await workspace.savePosition(
          id,
          ReadingPosition(anchor: {'page': 0}, progress: 1),
        );
        expect(current().reading.status, ReadingStatus.finished);
        expect((await WorkspaceService(store).loadBook(id)).progress, 1);
        for (final invalid in [
          ReadingPosition(anchor: {'page': -1}, progress: .2),
          ReadingPosition(anchor: {'page': 0}, progress: 1.1),
          ReadingPosition(
            anchor: {'page': 0},
            progress: .1,
            reference: 'bad\x00ref',
          ),
        ]) {
          await expectLater(
            workspace.savePosition(id, invalid),
            throwsA(
              isA<OperationFailure>()
                  .having((e) => e.operation, 'operation', 'saveReading')
                  .having((e) => e.kind, 'kind', FailureKind.invalidData),
            ),
          );
        }
        expect(current().progress, 1);
        expect((await WorkspaceService(store).loadBook(id)).progress, 1);
      },
    );
  });
}
