import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/annotation_limits.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  test('a slow creation and Save serialize newer revisions into one stable annotation', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    try {
      gate.putEntered = Completer<void>();
      gate.putProceed = Completer<void>();
      await f.openSelectionNote();
      await f.action('noteDraft', {'note': 'First revision'});
      await gate.putEntered!.future;
      final id = f.drafts.sources.values.single.id;
      await f.action('noteDraft', {'note': 'Second revision'});
      await f.action('noteDraft', {'note': 'Newest\nrevision'});
      final saving = f.action('highlight', {'note': 'Newest\nrevision'});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(f.drafts.drafts[id]!.text, 'Newest\nrevision');
      expect(f.drafts.sources.keys, [id]);
      gate.putProceed!.complete();
      await saving;
      await f.notes.flush();
      expect(gate.calls.where((c) => c == InsertAnnotation), hasLength(1));
      await f.verifyNote(id, 'Newest\nrevision');
    } finally {
      if (gate.putProceed?.isCompleted == false) gate.putProceed!.complete();
      await f.dispose();
    }
  });

  test('late creation failure retains the newest revision for its inactive book and ignores the old presentation', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    try {
      final second =
          (await f.container
                  .read(workspaceControllerProvider.notifier)
                  .openPath(p.absolute('test/fixtures/reflowable.epub')))
              .books
              .single;
      gate.failPut = true;
      gate.putEntered = Completer<void>();
      gate.putProceed = Completer<void>();
      await f.openSelectionNote();
      final old = Map.of(f.panelSnapshot);
      await f.action('noteDraft', {'note': 'First text'});
      await gate.putEntered!.future;
      final source = f.drafts.sources.values.single;
      await f.action('noteDraft', {'note': 'Latest protected text'});
      final switching = f.reader.open(second.id);
      gate.putProceed!.complete();
      await switching;
      await f.event('ready');
      await f.event('opened');
      expectSync(f.drafts.drafts.values.any((d) => d.error != null), isTrue);
      expectSync(f.state.bookId, second.id);
      expectSync(f.drafts.drafts[source.id]!.text, 'Latest protected text');
      await f.event('popoverAction', {
        'session': old['session'],
        'presentation': old['presentation'],
        'action': 'noteDraft',
        'note': 'Obsolete text',
      });
      expectSync(f.drafts.drafts[source.id]!.text, 'Latest protected text');
      gate.failPut = false;
      await f.notes.flush();
      expectSync(
        (await f.store.execute(LoadAnnotations(source.bookId))).single.note,
        'Latest protected text',
      );
      expectSync(await f.store.execute(LoadAnnotations(second.id)), isEmpty);
      expectSync(f.reader.annotations, isEmpty);
      // The newer revision may attempt autosave while the other book opens.
      // Only an insertion that reached the real store can create a record.
      expectSync(gate.successfulPuts, hasLength(1));
      await f.reader.open(source.bookId);
      await f.event('ready');
      await f.event('opened');
      await f.verifyNote(source.id, 'Latest protected text');
    } finally {
      gate.failPut = false;
      if (gate.putProceed?.isCompleted == false) {
        gate.putProceed!.complete();
      }
      await f.dispose();
    }
  });

  for (final outcome in ['confirm', 'cancel', 'later edit', 'failed delete']) {
    test(
      'pending creation discard: $outcome settles the insertion without touching another annotation',
      () async {
        late AnnotationStoreGate gate;
        final f = await ReaderFixture.create(
          'text.pdf',
          wrapStore: (s) => gate = AnnotationStoreGate(s),
        );
        try {
          await f.event('location', {
            'anchor': {'page': 1},
          });
          await f.reader.toggleBookmark(note: 'Unrelated saved note');
          final other = f.reader.annotations.single;
          gate.putEntered = Completer<void>();
          gate.putProceed = Completer<void>();
          await f.openSelectionNote();
          await f.action('noteDraft', {'note': 'Pending creation'});
          await gate.putEntered!.future;
          final source = f.drafts.sources.values.single;
          final decision = Completer<bool>();
          final discarding = f.notes.discard(
            source.id,
            confirm: () => decision.future,
          );
          await Future<void>.delayed(const Duration(milliseconds: 650));
          expect(f.drafts.resolving, contains(source.id));
          if (outcome == 'later edit') {
            f.notes.edit(source, 'Later valid creation');
          }
          if (outcome == 'failed delete') gate.failDelete = true;
          gate.putProceed!.complete();
          decision.complete(outcome != 'cancel');
          if (outcome == 'failed delete') {
            await expectLater(discarding, throwsA(isA<FileSystemException>()));
            expect(f.drafts.drafts[source.id]!.creating, isTrue);
            expect(f.drafts.drafts[source.id]!.creationWritten, isTrue);
            expect(f.drafts.drafts[source.id]!.text, 'Pending creation');
            gate.failDelete = false;
            await f.notes.discard(source.id, confirm: () async => true);
          } else {
            await discarding;
          }
          await f.notes.flush();
          final records = await f.store.execute(LoadAnnotations(source.bookId));
          expect(
            records.singleWhere((a) => a.id == other.id).note,
            'Unrelated saved note',
          );
          final created = records.where((a) => a.id == source.id);
          if (outcome == 'cancel' || outcome == 'later edit') {
            expect(
              created.single.note,
              outcome == 'cancel' ? 'Pending creation' : 'Later valid creation',
            );
          } else {
            expect(created, isEmpty);
            await f.verifyNote(other.id, 'Unrelated saved note');
            // An old popover callback after discard cannot turn into a new note.
            await f.action('noteDraft', {'note': 'Obsolete callback'});
            await f.action('highlight', {'note': 'Obsolete callback'});
            await f.notes.flush();
            expect(
              (await f.store.execute(LoadAnnotations(source.bookId))).length,
              1,
            );
          }
        } finally {
          gate.failDelete = false;
          if (gate.putProceed?.isCompleted == false) {
            gate.putProceed!.complete();
          }
          await f.dispose();
        }
      },
    );
  }

  test('failed creation discard removes only its unsaved intent and remains absent after reopening', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    try {
      gate.failPut = true;
      await f.openSelectionNote();
      await f.action('noteDraft', {'note': 'Never inserted'});
      await waitForReader(
        () => f.drafts.drafts.values.any((d) => d.error != null),
      );
      final id = f.drafts.sources.keys.single;
      await f.notes.discard(id, confirm: () async => true);
      gate.failPut = false;
      await f.notes.flush();
      await f.action('noteDraft', {'note': 'Late callback'});
      await f.action('highlight', {'note': 'Late callback'});
      await f.reader.close();
      final book = f.container.read(workspaceControllerProvider).books.single;
      await f.reader.open(book.id);
      expect(await f.store.execute(LoadAnnotations(book.id)), isEmpty);
      expect(f.drafts.drafts, isEmpty);
    } finally {
      gate.failPut = false;
      await f.dispose();
    }
  });

  test('older update completion cannot overwrite a reopened editor revision, and deletion rejects stale callbacks', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    try {
      await f.openSelectionNote();
      await f.reader.highlight(note: 'Saved A');
      final a = f.reader.annotations.single;
      gate.entered = Completer<void>();
      gate.proceed = Completer<void>();
      f.notes.edit(a, 'Older B');
      final saving = f.notes.save(a.id);
      await gate.entered!.future;
      await f.openAnnotationNote(a);
      expect(f.panelSnapshot['note'], 'Older B');
      await f.action('noteDraft', {'note': 'Newer C'});
      gate.proceed!.complete();
      await saving;
      expect(f.drafts.drafts[a.id]!.text, 'Newer C');
      await f.notes.flush();
      await f.verifyNote(a.id, 'Newer C');
      await f.openAnnotationNote(a);
      final obsolete = Map.of(f.panelSnapshot);
      await f.notes.deleteAnnotation(a.id, confirm: () async => true);
      await f.action('noteDraft', {'note': 'Deleted text'});
      await f.action('highlight', {'note': 'Deleted text'});
      await f.action('annotationNote', {'note': 'Deleted text'});
      await f.notes.flush();
      expect(f.drafts.drafts, isEmpty);
      expect(await f.store.execute(LoadAnnotations(a.bookId)), isEmpty);
      await f.openSelectionNote();
      await f.event('popoverAction', {
        'presentation': obsolete['presentation'],
        'action': 'noteDraft',
        'note': 'Obsolete presentation',
      });
      expect(f.drafts.drafts, isEmpty);
    } finally {
      if (gate.proceed?.isCompleted == false) gate.proceed!.complete();
      await f.dispose();
    }
  });

  test('PDF defaults and bookmark toggle remain correct through changed viewport coordinates and saved appearance', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      expect(f.reader.appearance['flow'], 'scrolled');
      expect(f.reader.appearance['zoom'], 'fit-width');
      await f.event('location', {
        'anchor': {
          'page': 1,
          'point': [0, 700],
        },
        'reference': 'Page ii',
        'progress': .3,
      });
      await f.reader.toggleBookmark();
      expect(f.reader.bookmarked, isTrue);
      await f.event('location', {
        'anchor': {
          'page': 1,
          'point': [25, 400],
        },
        'reference': 'Page ii',
        'progress': .3,
      });
      expect(f.reader.bookmarked, isTrue);
      await f.reader.toggleBookmark();
      expect(f.reader.bookmarked, isFalse);
      expect(
        f.container.read(workspaceControllerProvider).annotations,
        isEmpty,
      );
      await f.reader.setAppearance({'zoom': 'fit-page', 'flow': 'paginated'});
      expect(f.reader.appearance['flow'], 'paginated');
      expect(f.reader.appearance['zoom'], 'fit-page');
      await f.reader.resetAppearance();
      expect(f.reader.appearance['zoom'], 'fit-width');
    } finally {
      await f.dispose();
    }
  });

  test('comic region notes retain protected drafts, independent bookmarks and private payloads', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'formats/comic-deflated.cbz',
      wrapStore: (store) => gate = AnnotationStoreGate(store),
    );
    try {
      final book = f.reader.book!;
      final descriptor = await f.store.execute(
        PreparePublication(book.id, book.path),
      );
      final index = jsonDecode(
        await File('${descriptor.cacheDirectory}.json').readAsString(),
      ) as Map;
      final page = {
        'kind': 'comic',
        'version': 1,
        'format': 'cbz',
        'page': 0,
        'pageId': index['pages'][0]['file'],
      };
      await f.event('metadata', {
        'pages': 7,
        'labels': ['1', '2', '3', '4', '5', '6', '7'],
      });
      await f.event('location', {
        'anchor': page,
        'progress': .1,
        'reference': 'Page 1',
        'noText': true,
      });
      expect(f.reader.textInteraction, isFalse);
      expect(f.reader.capabilities.comicPresentation, isTrue);
      expect(
        f.sidebarController.available(BookSidebarPanel.thumbnails),
        isTrue,
      );
      final query = f.state.query;
      f.reader.search('art');
      expect(f.state.query, query);
      await f.reader.beginRegion();
      expect(f.dispatches.last['action'], 'beginRegion');
      final region = {
        ...page,
        'region': [.1, .2, .3, .4],
      };
      gate.failPut = true;
      await f.event('regionSelected', {
        'anchor': region,
        'text': '',
        'reference': 'Page 1',
        'rect': {'x': 10, 'y': 20, 'width': 30, 'height': 40},
        'request': f.dispatches.last['request'],
      });
      expect(f.calls.where((c) => c.method == 'popover'), isEmpty);
      final created = f.drafts.sources.values.single;
      f.notes.edit(created, 'Private image note');
      try {
        await f.notes.save(created.id);
      } catch (_) {}
      await waitForReader(
        () =>
            f.drafts.drafts.isNotEmpty &&
            f.drafts.drafts.values.single.error != null,
      );
      final id = f.drafts.drafts.keys.single;
      expect(f.drafts.sources[id]!.kind, AnnotationKind.region);
      expect(f.drafts.sources[id]!.text, isEmpty);
      expect(f.drafts.drafts[id]!.text, 'Private image note');
      expect(await f.store.execute(LoadAnnotations(book.id)), isEmpty);
      gate.failPut = false;
      await f.notes.save(id);
      await f.reader.syncAnnotations();
      final projected =
          (f.dispatches.lastWhere((d) => d['action'] == 'annotations')['value']
                      as List)
                  .single
              as Map;
      expect(projected['annotationKind'], 'region');
      expect(projected['anchor'], region);
      expect(projected.containsKey('note'), isFalse);
      await f.reader.toggleBookmark();
      expect((await f.store.execute(LoadAnnotations(book.id))).length, 2);
      await f.reader.toggleBookmark();
      expect(
        (await f.store.execute(LoadAnnotations(book.id))).single.kind.name,
        'region',
      );
      await f.openAnnotationNote(f.reader.annotations.single);
      await f.action('annotationNote', {'note': 'Edited region note'});
      expect(
        (await f.store.execute(LoadAnnotations(book.id))).single.note,
        'Edited region note',
      );
      final popovers = f.calls.where((c) => c.method == 'popover').length;
      await f.event('regionSelected', {
        'session': 'obsolete',
        'anchor': region,
        'text': '',
      });
      expect(f.calls.where((c) => c.method == 'popover').length, popovers);
      await f.notes.deleteAnnotation(id, confirm: () async => true);
      expect(await f.store.execute(LoadAnnotations(book.id)), isEmpty);
    } finally {
      await f.dispose();
    }
  });
  testWidgets(
    'comic sidebar exposes page panels without publication text search',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('formats/comic-deflated.cbz');
        await f.event('metadata', {'pages': 3, 'fixed': true});
        await f.sidebarController.selectPanel(BookSidebarPanel.outline);
      });
      try {
        await tester.pumpWidget(sidebarApplication(f));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Search'), findsNothing);
        final entries = await chooseNativeMenu(
          tester,
          find.byKey(const ValueKey('reader-sidebar-view-menu')),
          'Thumbnails',
          settle: false,
        );
        expect(
          entries.map((e) => e['label']),
          containsAll(['Outline', 'Thumbnails', 'Annotations']),
        );
        expect(entries.any((e) => e['label'] == 'Search Results'), isFalse);

        await pumpUntilWorker(
          tester,
          () => f.dispatches.any(
            (d) =>
                d['action'] == 'thumbnailWindow' &&
                (d['pages'] as List).isNotEmpty,
          ),
          settle: false,
        );
        final request = f.dispatches.lastWhere(
          (d) =>
              d['action'] == 'thumbnailWindow' &&
              (d['pages'] as List).isNotEmpty,
        );
        await runWorkerAction(tester, () async {
          for (final page in request['pages'] as List) {
            await f.event('thumbnailError', {
              'request': request['request'],
              'page': page,
            });
          }
        });
        expect(f.sidebar.panel, BookSidebarPanel.thumbnails);
        expect(f.search.active, isFalse);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );
}
