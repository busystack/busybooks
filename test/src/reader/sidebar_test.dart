import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/annotations/domain/annotation_filter.dart';
import 'package:busybooks/src/annotations/domain/annotation_order.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/reading/presentation/reader_sidebar.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  testWidgets(
    'sidebar keyboard, scaling and saved view state preserve hierarchy without following ordinary scrolling',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      final toc = <Map<String, dynamic>>[
        {'id': 'group', 'label': 'Front matter', 'depth': 0},
        for (var i = 0; i < 60; i++)
          {
            'id': 'node-$i',
            'label': 'Section $i',
            'depth': 1,
            'href': '$i',
            'anchor': {
              'page': i,
              'point': [0, 700],
            },
          },
      ];
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('text.pdf');
        await f.checkedEvent('metadata', {
          'pages': 60,
          'labels': List.generate(60, (i) => '${i + 1}'),
          'toc': toc,
          'fixed': true,
        });
        await f.sidebarController.selectPanel(BookSidebarPanel.outline);
        await f.checkedEvent('location', {
          'tocId': 'node-0',
          'anchor': {'page': 0},
        });
      });
      try {
        await tester.pumpWidget(sidebarApplication(f));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Front matter'), findsNothing);
        expect(find.byTooltip('Section 0'), findsNothing);
        expect(
          find.ancestor(
            of: find.text('Section 0'),
            matching: find.byType(Tooltip),
          ),
          findsNothing,
        );
        expect(
          tester
              .widget<Semantics>(
                find.byKey(const ValueKey('outline-semantics-node-0')),
              )
              .properties
              .label,
          'Section 0',
        );
        final disclosure = find.byKey(
          const ValueKey('outline-disclosure-group'),
        );
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
        expect(find.text('Section 0'), findsNothing);
        final before = f.dispatches.where((e) => e['action'] == 'goto').length;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(find.text('Section 0'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await pumpUntilWorker(
          tester,
          () =>
              f.dispatches.where((d) => d['action'] == 'goto').length > before,
        );
        expect(f.dispatches.lastWhere((e) => e['action'] == 'goto')['anchor'], {
          'page': 0,
          'point': [0, 700],
        });
        expect(
          f.dispatches.where((e) => e['action'] == 'goto').length,
          before + 1,
        );
        await runWorkerAction(
          tester,
          () => f.checkedEvent('location', {
            'tocId': 'node-0',
            'anchor': {'page': 0},
          }),
        );
        final list = find.byKey(ValueKey('outline-tree-${f.state.bookId}'));
        await tester.drag(list, const Offset(0, -900));
        await tester.pumpAndSettle();
        final saved = f.container
            .read(bookSidebarProvider(f.state.bookId!))
            .scroll['outline']!;
        expect(saved, greaterThan(100));
        await runWorkerAction(
          tester,
          () => f.checkedEvent('location', {
            'tocId': 'node-1',
            'anchor': {'page': 1},
          }),
        );
        await tester.pumpAndSettle();
        expect(
          f.container
              .read(bookSidebarProvider(f.state.bookId!))
              .scroll['outline'],
          saved,
        );
        await runWorkerAction(
          tester,
          () => f.sidebarController.selectPanel(BookSidebarPanel.annotations),
        );
        await runWorkerAction(
          tester,
          () => f.sidebarController.selectPanel(BookSidebarPanel.outline),
        );
        expect(
          f.container
              .read(bookSidebarProvider(f.state.bookId!))
              .scroll['outline'],
          saved,
        );
        await runWorkerAction(tester, f.sidebarController.toggleOpen);
        await runWorkerAction(tester, f.sidebarController.toggleOpen);
        expect(
          f.container
              .read(bookSidebarProvider(f.state.bookId!))
              .scroll['outline'],
          saved,
        );
        await tester.pumpWidget(
          sidebarApplication(f, direction: TextDirection.rtl, scale: 2),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final entries = await chooseNativeMenu(
          tester,
          find.byKey(const ValueKey('reader-sidebar-view-menu')),
          null,
        );
        expect(
          entries.singleWhere((e) => e['label'] == 'Outline')['shortcut'],
          const BusyBooksKeyBinding(
            LogicalKeyboardKey.f8,
            control: true,
            shift: true,
            alt: true,
          ).label,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );
  test('closing during PDF outline resolution preserves chapter links across restart', () async {
    const chapter = {'id': 'n', 'label': 'Chapter', 'depth': 0, 'href': ''};
    const destination = {
      'page': 0,
      'point': [12, 500],
    };
    final f = await ReaderFixture.create('text.pdf');
    final directory = f.directory;
    addTearDown(() => directory.delete(recursive: true));
    final id = f.state.bookId!;
    try {
      await f.checkedEvent('metadata', {
        'toc': [
          {...chapter, 'href': '0', 'anchor': destination},
        ],
      });
      final saved = (await f.store.execute(LoadBook(id)))
          .details
          .outline!
          .single;
      expect(saved['anchor'], destination);
      await f.checkedEvent('metadata', {
        'outlineRevision': 1,
        'tocOffset': 0,
        'tocComplete': true,
        'toc': [chapter],
      });
      expect(f.state.toc.single, chapter);
      // Interrupt the transfer before any destination patch or failure event.
    } finally {
      await f.dispose(deleteDirectory: false);
    }
    final reopened = await ReaderFixture.create(
      'text.pdf',
      profileDirectory: directory,
    );
    try {
      expect(reopened.state.bookId, id);
      final stored = (await reopened.store.execute(LoadBook(id)))
          .details
          .outline!
          .single;
      expect(stored, {...chapter, 'href': '0', 'anchor': destination});
      expect(reopened.reader.book!.details.outline!.single, stored);
    } finally {
      await reopened.dispose(deleteDirectory: false);
    }
  });

  test('sidebar metadata chunks retain identities, reject stale updates and keep the publication usable on optional failure', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      final id = f.state.bookId!;
      await f.checkedEvent('metadata', {
        'pages': 4,
        'tocOffset': 0,
        'tocComplete': false,
        'outlineRevision': 8,
        'toc': [
          {'id': 'g', 'label': 'Contents', 'depth': 0},
        ],
      });
      expect(f.state.toc, isEmpty);
      await f.checkedEvent('metadata', {
        'tocOffset': 1,
        'tocComplete': true,
        'outlineRevision': 8,
        'toc': [
          {'id': 'c', 'label': 'Same', 'depth': 1, 'href': ''},
        ],
      });
      expect(f.state.outline.roots.single.children.single.id, 'c');
      f.container.read(bookSidebarProvider(id).notifier).toggle('g');
      await f.checkedEvent('metadata', {
        'outlineRevision': 8,
        'tocUpdates': [
          {
            'id': 'c',
            'anchor': {
              'page': 2,
              'point': [12, 500],
            },
            'href': '2',
          },
        ],
        'tocResolved': true,
      });
      expect(f.state.outline.byId['c']!.destination, {
        'page': 2,
        'point': [12, 500],
      });
      expect(f.container.read(bookSidebarProvider(id)).expanded, isEmpty);
      await f.checkedEvent('metadata', {
        'outlineRevision': 7,
        'tocUpdates': [
          {
            'id': 'c',
            'anchor': {'page': 0},
          },
        ],
      });
      await f.checkedEvent('metadata', {'session': 'obsolete', 'toc': []});
      expect(f.state.outline.byId['c']!.destination!['page'], 2);
      final stored = await f.store.execute(LoadBook(id));
      expect((stored.details.outline as List).last['anchor'], {
        'page': 2,
        'point': [12, 500],
      });
      final archive = p.join(f.directory.path, 'outline.busybooks');
      await f.store.execute(
        CreateBackup(archive, preferences: {'readerPanel': 'outline'}),
      );
      final restored = await ReadingDataStore.open(
        p.join(f.directory.path, 'outline-restored'),
      );
      try {
        await restored.execute(RestoreBackup(archive));
        final restoredBook = await restored.execute(LoadBook(id));
        expect(restoredBook.id, id);
        expect(restoredBook.details.outline, stored.details.outline);
        expect(restoredBook.format, 'pdf');
      } finally {
        await restored.close();
      }
      await f.checkedEvent('metadata', {
        'outlineRevision': 9,
        'tocOffset': 0,
        'tocComplete': true,
        'toc': [
          {'id': 'c', 'label': 'New structure', 'depth': 0, 'href': ''},
        ],
      });
      expect(f.state.toc.single['label'], 'New structure');
      await f.checkedEvent('metadata', {'outlineFailed': true});
      expect(
        (await f.store.execute(LoadBook(id))).details.outline,
        stored.details.outline,
      );
      expect(f.state.ready, isTrue);
      expect(f.state.error, isNull);
      expect(f.state.outlineStatus, 'error');
      await f.reader.reloadOutline();
      expect(f.dispatches.last['action'], 'outline');
      await f.checkedEvent('metadata', {'toc': []});
      expect(f.state.outlineStatus, 'ready');
      expect(f.state.outline.ordered, isEmpty);
    } finally {
      await f.dispose();
    }
  });
  testWidgets(
    'sidebar PDF previews wait for usability, request a bounded window and retry failures explicitly',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('image-only.pdf', initialize: false);
        await f.checkedEvent('ready');
        await f.checkedEvent('metadata', {
          'pages': 1000,
          'labels': List.generate(1000, (i) => i == 0 ? 'iv' : '${i - 25}'),
          'fixed': true,
        });
        await f.sidebarController.selectPanel(BookSidebarPanel.thumbnails);
      });
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: f.container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SizedBox(
                  width: BusyBooksSizes.sidebarWidth,
                  child: ReadingSidebarBody(bookId: f.state.bookId!),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          f.dispatches.where((d) => d['action'] == 'thumbnailWindow'),
          isEmpty,
        );
        await runWorkerAction(
          tester,
          () => f.checkedEvent('opened'),
          settle: false,
        );
        await runWorkerAction(tester, () => f.reader.show(true), settle: false);
        await pumpUntilWorker(
          tester,
          () => f.dispatches.any((d) => d['action'] == 'thumbnailWindow'),
          settle: false,
        );
        await tester.pump();
        final window = f.dispatches.lastWhere(
          (d) => d['action'] == 'thumbnailWindow',
        );
        final requested = (window['pages'] as List).cast<int>();
        expect(requested.length, inInclusiveRange(1, 12));
        expect(requested, contains(0));
        final png =
            'data:image/png;base64,${base64Encode(image.encodePng(image.Image(width: 4, height: 2)))}';
        await runWorkerAction(
          tester,
          () => f.checkedEvent('thumbnail', {
            'request': window['request'],
            'page': 0,
            'data': png,
            'width': 4,
            'height': 2,
          }),
          settle: false,
        );
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
        expect(find.text('Page iv'), findsOneWidget);
        await runWorkerAction(
          tester,
          () => f.checkedEvent('thumbnailError', {
            'request': window['request'],
            'page': 1,
            'message': 'injected failure',
          }),
          settle: false,
        );
        await tester.pump();
        expect(find.text('Page preview could not be loaded.'), findsOneWidget);
        final prior = f.dispatches.length;
        await tester.pump();
        await tester.pump();
        expect(f.dispatches.length, prior);
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(f.dispatches.last['action'], 'thumbnail');
        expect(f.dispatches.last['page'], 1);
        await tester.drag(find.byType(ListView), const Offset(0, -2000));
        await tester.pump();
        await tester.pump();
        final moved = f.dispatches.lastWhere(
          (d) => d['action'] == 'thumbnailWindow',
        );
        expect(moved['request'], isNot(window['request']));
        expect((moved['pages'] as List).length, lessThanOrEqualTo(12));
        await runWorkerAction(
          tester,
          () => f.checkedEvent('thumbnail', {
            'request': window['request'],
            'page': 1,
            'data': png,
            'width': 4,
            'height': 2,
          }),
          settle: false,
        );
        expect(f.state.thumbnails.containsKey(1), isFalse);
        expect(f.state.error, isNull);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );
  test('sidebar preview eviction retains the current visible window while adding nearby pages', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.checkedEvent('metadata', {'pages': 100});
      final png =
          'data:image/png;base64,${base64Encode(image.encodePng(image.Image(width: 4, height: 2)))}';
      Future<void> preview(int page) async {
        await f.checkedEvent('thumbnail', {
          'request': f.dispatches.lastWhere(
            (d) => d['action'] == 'thumbnailWindow',
          )['request'],
          'page': page,
          'data': png,
          'width': 4,
          'height': 2,
        });
      }

      for (var page = 0; page < 32; page++) {
        f.reader.requestThumbnailWindow([page]);
        await preview(page);
      }
      expect(f.state.thumbnails.length, 32);
      f.reader.requestThumbnailWindow([0, 32]);
      await preview(32);
      expect(f.state.thumbnails.keys, containsAll([0, 32]));
      expect(f.state.thumbnails.length, 32);
      expect(f.state.thumbnails.containsKey(1), isFalse);
      expect(f.state.thumbnailPending, isEmpty);
    } finally {
      await f.dispose();
    }
  });
  testWidgets(
    'sidebar annotation filters show protected drafts and deletion never resurrects them',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      late ReadingAnnotation highlight, bookmark;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          wrapStore: (s) => gate = AnnotationStoreGate(s),
        );
        await f.openSelectionNote();
        await f.reader.highlight(note: 'Saved A');
        highlight = f.reader.annotations.single;
        await f.checkedEvent('location', {
          'anchor': {'page': 0},
          'progress': 0,
        });
        await f.reader.toggleBookmark();
        bookmark = f.reader.annotations.singleWhere(
          (a) => a.kind == AnnotationKind.bookmark,
        );
        gate.fail = true;
        f.notes.edit(highlight, 'Protected B\n${'long ' * 10000}');
        try {
          await f.notes.save(highlight.id);
        } catch (_) {}
        await f.sidebarController.selectPanel(BookSidebarPanel.annotations);
      });
      try {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const yaru = MethodChannel('yaru_window');
        const events = EventChannel('yaru_window/events');
        messenger.setMockMethodCallHandler(
          yaru,
          (c) async => c.method == 'state' ? <String, Object?>{} : null,
        );
        messenger.setMockStreamHandler(
          events,
          MockStreamHandler.inline(onListen: (_, sink) {}),
        );
        addTearDown(() {
          messenger.setMockMethodCallHandler(yaru, null);
          messenger.setMockStreamHandler(events, null);
        });
        await tester.pumpWidget(sidebarApplication(f));
        await tester.pumpAndSettle();
        final row = find.byKey(ValueKey('annotation-row-${highlight.id}'));
        final bookmarkRow = find.byKey(
          ValueKey('annotation-row-${bookmark.id}'),
        );
        expect(row, findsOneWidget);
        expect(bookmarkRow, findsOneWidget);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(row).flagsCollection.isSelected,
          Tristate.isTrue,
        );
        final rowAction = find.descendant(
          of: row,
          matching: find.bySemanticsLabel('More Actions'),
        );
        expect(tester.getSemantics(rowAction).flagsCollection.isButton, true);
        expect(find.textContaining('Protected B'), findsNothing);
        expect(find.text('Saved A'), findsNothing);
        Future<List<dynamic>> labels(Finder annotationRow) async =>
            (await chooseNativeMenu(
              tester,
              find.descendant(
                of: annotationRow,
                matching: find.byType(BusyBooksHeaderPopupMenuButton<String>),
              ),
              null,
            )).map((entry) => entry['label']).toList();
        expect(await labels(row), contains('Edit Note'));
        expect(await labels(bookmarkRow), contains('Add Note'));
        for (final (input, label) in [
          ('   ', 'Add Note'),
          ('Pending note', 'Edit Note'),
          ('', 'Add Note'),
        ]) {
          f.notes.edit(bookmark, input);
          await tester.pump();
          expect(await labels(bookmarkRow), contains(label));
        }
        final sort = find.byWidgetPredicate(
          (w) =>
              w is BusyBooksToolbarMenuButton<AnnotationSort> &&
              w.label == 'Sort',
        );
        final sortItems = await chooseNativeMenu(
          tester,
          sort,
          'Recently added',
        );
        expect(
          sortItems.singleWhere((e) => e['label'] == 'Book order')['selected'],
          true,
        );
        expect(f.sidebar.sort, AnnotationSort.recentlyAdded);
        final filter = find.byWidgetPredicate(
          (w) => w is BusyBooksToolbarMenuButton<Object> && w.label == 'Filter',
        );
        final filterItems = await chooseNativeMenu(tester, filter, 'Bookmarks');
        expect(
          filterItems.singleWhere(
            (e) => e['label'] == 'All types',
          )['mutuallyExclusive'],
          true,
        );
        expect(
          filterItems.singleWhere(
            (e) => e['label'] == 'With notes only',
          )['mutuallyExclusive'],
          false,
        );
        expect(bookmarkRow, findsOneWidget);
        expect(row, findsNothing);
        await chooseNativeMenu(tester, filter, 'With notes only');
        expect(bookmarkRow, findsNothing);
        await chooseNativeMenu(tester, filter, 'Highlights');
        expect(row, findsOneWidget);
        expect(bookmarkRow, findsNothing);
        gate.fail = false;
        gate.failDelete = true;
        await chooseNativeMenu(
          tester,
          find.descendant(
            of: row,
            matching: find.byType(BusyBooksHeaderPopupMenuButton<String>),
          ),
          'Delete',
        );
        await tester.tap(
          find
              .descendant(
                of: find.byType(BusyBooksDialogShell),
                matching: find.text('Delete'),
              )
              .last,
        );
        await pumpUntilWorker(
          tester,
          () => find.text('Error').evaluate().isNotEmpty,
        );
        expect(f.drafts.drafts.containsKey(highlight.id), isTrue);
        await closeActionError(tester);
        gate.failDelete = false;
        gate.fail = false;
        await runWorkerAction(
          tester,
          () =>
              f.notes.deleteAnnotation(highlight.id, confirm: () async => true),
        );
        await runWorkerAction(tester, f.notes.flush);
        await f.reader.syncAnnotations();
        await tester.pump();
        expect(f.reader.annotations.map((a) => a.id), [bookmark.id]);
        expect(f.drafts.drafts.containsKey(highlight.id), isFalse);
        final saved = await tester.runAsync(
          () => f.store.execute(LoadAnnotations(f.state.bookId!)),
        );
        expect(saved!.map((a) => a.id), [bookmark.id]);
        expect(tester.takeException(), isNull);
      } finally {
        gate.fail = false;
        gate.failDelete = false;
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );
  test('sidebar preferences survive close/reopen while session filters and PDF capabilities do not leak to another book', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      final id = f.state.bookId!;
      await f.checkedEvent('metadata', {
        'toc': [
          {'id': 'g', 'label': 'Group', 'depth': 0},
          {
            'id': 'n',
            'label': 'Child',
            'depth': 1,
            'href': '0',
            'anchor': {'page': 0},
          },
        ],
      });
      f.container.read(bookSidebarProvider(id).notifier).toggle('g');
      await f.sidebarController.selectPanel(BookSidebarPanel.annotations);
      f.container
          .read(bookSidebarProvider(id).notifier)
          .filter(type: AnnotationTypeFilter.bookmarks, withNotes: true);
      final session = f.container.read(bookSidebarProvider(id).notifier);
      final router = f.container.read(appRouterProvider);
      for (final route in ['/notebook/$id', '/read/$id']) {
        router.go(route);
        await f.container.pump();
        expect(
          f.container.read(bookSidebarProvider(id).notifier),
          same(session),
        );
        expect(f.sidebar.filter, AnnotationTypeFilter.bookmarks);
        expect(f.sidebar.withNotes, isTrue);
        expect(f.sidebar.expanded, isEmpty);
      }
      final workspace = f.container.read(workspaceControllerProvider.notifier);
      final other = await workspace.openPath(
        p.absolute('test/fixtures/fixed-layout.epub'),
      );
      await f.reader.open(other.books.single.id);
      await f.checkedEvent('ready');
      await f.checkedEvent('opened');
      expect(
        f.sidebarController.available(BookSidebarPanel.thumbnails),
        isFalse,
      );
      await f.sidebarController.selectPanel(BookSidebarPanel.thumbnails);
      expect(f.sidebar.panel, isNot(BookSidebarPanel.thumbnails));
      expect(
        f.container.read(bookSidebarProvider(f.state.bookId!)).filter,
        AnnotationTypeFilter.all,
      );
      await f.reader.close();
      await workspace.loadBook(id, activate: true);
      await f.reader.open(id);
      await f.checkedEvent('ready');
      await f.checkedEvent('opened');
      expect(f.sidebar.panel, BookSidebarPanel.annotations);
      // The old session was replaced and closed. Only saved application
      // preferences survive. Transient presentation state and subscriptions
      // belong to the active book session, rather than every visited book.
      expect(
        f.container.read(bookSidebarProvider(id)).filter,
        AnnotationTypeFilter.all,
      );
      expect(f.container.read(bookSidebarProvider(id)).withNotes, isFalse);
      expect(f.container.read(bookSidebarProvider(id)).expanded, {'g'});
      await workspace.createCollection('Collection context');
      await workspace.addBooks([p.absolute('test/fixtures/text.pdf')]);
      expect(f.sidebarController.available(BookSidebarPanel.books), isTrue);
    } finally {
      await f.dispose();
    }
  });
}
