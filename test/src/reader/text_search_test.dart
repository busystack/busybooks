import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/book_workspace/presentation/book_header.dart';
import 'package:busybooks/src/library/domain/annotation_limits.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  testWidgets(
    'selection search synchronizes the header without jumping or resetting IME input',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'reflowable.epub',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel(nativeMenuChannelName),
        (call) async {
          if (call.method == 'show') {
            final entries = nativeLeaves(
              (call.arguments as Map)['entries'] as List,
            );
            return entries.indexWhere(
              (e) => e['label'] == 'Search in This Book',
            );
          }
          return null;
        },
      );
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        await runWorkerAction(
          tester,
          () => f.searchController.open(category: BookSearchCategory.bookText),
        );
        for (final term in [
          'word',
          'Über den Wolken — 東京',
          'footnote déjà vu',
        ]) {
          await runWorkerAction(tester, () async {
            await f.event('selection', {
              'anchor': {'cfi': 'epubcfi(/6/2!/4/2:0)'},
              'text': '  $term  ',
              'settled': true,
              if (term.startsWith('footnote')) 'note': true,
            });
            // Native focus and a footnote closing can collapse the live range.
            await f.event('selection', {'anchor': null, 'text': ''});
          });
          await pumpUntilWorker(tester, () => f.state.query == '  $term  ');
          final field = find.descendant(
            of: find.byKey(const ValueKey('book-header-search')),
            matching: find.byType(TextField),
          );
          expect(tester.widget<TextField>(field).controller!.text, '  $term  ');
          expect(f.state.query, '  $term  ');
          expect(f.search.active, isTrue);
          expect((f.sidebar.open || f.search.active), isTrue);
          expect(f.sidebar.panel, BookSidebarPanel.outline);
          expect(f.state.currentMatch, -1);
          expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
          expect(
            f.dispatches.lastWhere((d) => d['action'] == 'search')['query'],
            '  $term  ',
          );
        }
        final field = find.descendant(
          of: find.byKey(const ValueKey('book-header-search')),
          matching: find.byType(TextField),
        );
        await tester.showKeyboard(field);
        const value = TextEditingValue(
          text: 'Komposition 東京',
          selection: TextSelection.collapsed(offset: 4),
          composing: TextRange(start: 0, end: 11),
        );
        tester.testTextInput.updateEditingValue(value);
        await tester.pump();
        await runWorkerAction(
          tester,
          () => f.event('navigation', {'back': true}),
        );
        expect(tester.widget<TextField>(field).controller!.value, value);
        expect(f.state.query, value.text);
      } finally {
        messenger.setMockMethodCallHandler(
          const MethodChannel(nativeMenuChannelName),
          null,
        );
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  for (final fixture in ['reflowable.epub', 'text.pdf']) {
    test(
      'selection search $fixture repeats without navigation and retains revisions and return commands',
      () async {
        final f = await ReaderFixture.create(fixture);
        try {
          await f.openSelectionNote();
          await f.action('searchSelection');
          await waitForReader(
            () => f.dispatches.any((d) => d['action'] == 'search'),
          );
          final old = f.dispatches.lastWhere(
            (d) => d['action'] == 'search',
          )['queryId'];
          await f.event('match', {
            'queryId': old,
            'anchor': {'page': 1},
            'excerpt': 'ABC',
          });
          await f.event('searchDone', {'queryId': old});
          await f.openSelectionNote();
          await f.action('searchSelection');
          await waitForReader(
            () =>
                f.dispatches.lastWhere(
                  (d) => d['action'] == 'search',
                )['queryId'] !=
                old,
          );
          final next = f.dispatches.lastWhere(
            (d) => d['action'] == 'search',
          )['queryId'];
          expect(next, greaterThan(old as int));
          expect(f.search.active, isTrue);
          expect(f.state.matches, isEmpty);
          expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
          await f.event('match', {
            'queryId': old,
            'anchor': {'page': 3},
            'excerpt': 'obsolete',
          });
          expect(f.state.matches, isEmpty);
          final anchor = fixture.endsWith('pdf')
              ? {'page': 1}
              : {'cfi': 'result'};
          await f.event('match', {
            'queryId': next,
            'anchor': anchor,
            'excerpt': 'ABC',
          });
          await f.event('searchDone', {'queryId': next});
          await f.reader.selectMatch(0);
          expect(f.dispatches.last['anchor'], anchor);
          await f.reader.send('back');
          expect(f.dispatches.last['action'], 'back');
          await f.reader.send('forward');
          expect(f.dispatches.last['action'], 'forward');
          await f.reader.cancelSearch();
          await f.event('match', {
            'queryId': next,
            'anchor': anchor,
            'excerpt': 'cancelled',
          });
          expect(f.state.matches, hasLength(1));
          expect(f.state.searchStatus, 'cancelled');
        } finally {
          await f.dispose();
        }
      },
    );
  }

  test('selection search preserves literal surrounding whitespace while lookup trims', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      await f.event('selection', {
        'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
        'text': ' library ',
        'reference': 'Chapter 1',
      });
      expect(f.reader.controls.captureSelection()!.text, 'library');
      expect(
        f.reader.controls.captureSelection(preserveWhitespace: true)!.text,
        ' library ',
      );
      await f.reader.controls.searchSelection();
      await waitForReader(
        () => f.dispatches.any((d) => d['action'] == 'search'),
      );
      expect(
        f.dispatches.lastWhere((d) => d['action'] == 'search')['query'],
        ' library ',
      );
      expect(f.search.query, ' library ');
    } finally {
      await f.dispose();
    }
  });

  test(
    'reader search preserves whitespace and counts bounded publication windows',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.event('location', {
          'anchor': {'page': 0},
          'progress': .1,
          'noText': true,
        });
        f.reader.search('  literal .*  ', offset: 400, limit: 200);
        await waitForReader(
          () => f.dispatches.any((d) => d['action'] == 'search'),
        );
        final command = f.dispatches.lastWhere((d) => d['action'] == 'search');
        expect(command['query'], '  literal .*  ');
        expect(command['offset'], 400);
        expect(command['limit'], 200);
        final waiting = f.reader.waitForSearch();
        await f.event('match', {
          'queryId': command['queryId'],
          'anchor': {'page': 3},
          'excerpt': '  literal .*  ',
          'index': 400,
        });
        await f.event('pageText', {'page': 0, 'noText': true, 'text': ''});
        expect(f.state.query, '  literal .*  ');
        expect(f.state.searching, isTrue);
        await f.event('searchDone', {
          'queryId': command['queryId'],
          'total': 1200,
        });
        expect(await waiting, isTrue);
        expect(f.state.searchTotal, 1200);
        expect(f.state.searchOffset, 400);
        expect(f.state.matches.single['index'], 400);
        expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
        f.reader.search(' ');
        await waitForReader(
          () =>
              f.dispatches.lastWhere((d) => d['action'] == 'search')['query'] ==
              ' ',
        );
        expect(f.state.searching, isTrue);
        final obsolete = f.reader.waitForSearch();
        f.reader.search('');
        expect(await obsolete, isFalse);
        expect(f.state.matches, isEmpty);
        expect(f.state.searchTotal, 0);
        expect(f.state.searchStatus, 'idle');
      } finally {
        await f.dispose();
      }
    },
  );

  test('reader occurrence windows reject cancellation and preserve complete counts', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      f.reader.search('library');
      await waitForReader(
        () => f.dispatches.any((d) => d['action'] == 'search'),
      );
      final first = f.dispatches.lastWhere((d) => d['action'] == 'search');
      await f.event('match', {
        'queryId': first['queryId'],
        'anchor': {'cfi': 'first'},
        'excerpt': 'library',
      });
      await f.event('searchDone', {'queryId': first['queryId'], 'total': 1201});
      expect(await f.reader.loadSearchWindow(0), isTrue);
      final loading = f.reader.loadSearchWindow(1200);
      await waitForReader(
        () =>
            f.dispatches.lastWhere((d) => d['action'] == 'search')['offset'] ==
            1200,
      );
      final last = f.dispatches.lastWhere((d) => d['action'] == 'search');
      await f.event('match', {
        'queryId': last['queryId'],
        'anchor': {'cfi': 'last'},
        'excerpt': 'library',
        'index': 1200,
      });
      await f.event('searchDone', {'queryId': last['queryId'], 'total': 1201});
      expect(await loading, isTrue);
      expect(f.state.searchTotal, 1201);
      expect(f.state.matches, hasLength(1));
      final cancelled = f.reader.loadSearchWindow(300);
      await f.reader.cancelSearch();
      expect(await cancelled, isFalse);
      expect(f.state.searchStatus, 'cancelled');
    } finally {
      await f.dispose();
    }
  });

  test('header search survives sidebar changes and rejects obsolete results before and after cancellation', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      expect(f.state.searchStatus, 'idle');
      f.searchController.open(category: BookSearchCategory.bookText);
      f.reader.search('old');
      await Future<void>.delayed(const Duration(milliseconds: 330));
      final old = f.dispatches.lastWhere(
        (m) => m['action'] == 'search',
      )['queryId'];
      f.reader.search('library');
      await Future<void>.delayed(const Duration(milliseconds: 330));
      final current = f.dispatches.lastWhere(
        (m) => m['action'] == 'search',
      )['queryId'];
      await f.event('match', {
        'queryId': old,
        'excerpt': 'obsolete',
        'anchor': {'cfi': 'old'},
      });
      expect(f.state.matches, isEmpty);
      await f.event('match', {
        'queryId': current,
        'excerpt': 'A quiet library',
        'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)'},
      });
      await f.event('searchDone', {'queryId': current});
      f.sidebarController.selectPanel(BookSidebarPanel.annotations);
      f.searchController.open(category: BookSearchCategory.bookText);
      expect(f.state.query, 'library');
      expect(f.state.matches.single['excerpt'], 'A quiet library');
      await f.reader.selectMatch(0);
      expect(f.state.currentMatch, 0);
      expect(f.dispatches.last['anchor'], f.state.matches.single['anchor']);
      await f.reader.cancelSearch();
      await f.event('match', {'queryId': current, 'excerpt': 'late'});
      expect(f.state.matches.length, 1);
      expect(f.state.searchStatus, 'cancelled');
      f.reader.search('');
      expect(f.state.searchStatus, 'idle');
      expect(f.state.matches, isEmpty);
    } finally {
      await f.dispose();
    }
  });

  testWidgets(
    'search retires navigation tooltips and keeps Close Search above native content',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.sidebarController.setOpen(true);
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: Offset.zero);
        addTearDown(pointer.removePointer);
        await pointer.moveTo(
          tester.getCenter(find.byKey(const ValueKey('book-home'))),
        );
        await tester.pump(const Duration(seconds: 1));
        await pumpUntilWorker(
          tester,
          () => f.calls.any((c) => c.method == 'headerHint'),
        );
        final hint =
            f.calls.lastWhere((call) => call.method == 'headerHint').arguments
                as Map;
        expect(hint['message'], 'Home');
        final anchor = hint['anchor'] as Map;
        expect(
          anchor['y'] + anchor['height'],
          lessThanOrEqualTo(tester.getRect(find.byType(BookHeader)).bottom),
        );
        expect(find.text('Home'), findsNothing);
        await pointer.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        expect(
          f.calls
              .lastWhere((call) => call.method == 'hideHeaderHint')
              .arguments,
          hint['id'],
        );
        final selector = find.descendant(
          of: find.byKey(const ValueKey('reader-sidebar-view-menu')),
          matching: find.byType(Tooltip),
        );
        await pointer.moveTo(tester.getCenter(selector));
        await tester.pump(const Duration(seconds: 1));
        await pumpUntilWorker(
          tester,
          () => f.calls.any(
            (c) =>
                c.method == 'headerHint' &&
                (c.arguments as Map)['message'] == 'Sidebar View',
          ),
        );
        final selectorHint =
            f.calls.lastWhere((c) => c.method == 'headerHint').arguments as Map;
        expect(selectorHint['message'], 'Sidebar View');
        await runWorkerAction(
          tester,
          () => f.searchController.open(
            category: BookSearchCategory.annotations,
            query: 'query',
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Sidebar View'), findsNothing);
        final clear = find.descendant(
          of: find.byKey(const ValueKey('book-header-search')),
          matching: find.byType(Tooltip),
        );
        final clearLabel = MaterialLocalizations.of(tester.element(clear))
            .clearButtonTooltip;
        expect(tester.widget<Tooltip>(clear).message, clearLabel);
        await pointer.moveTo(tester.getCenter(clear));
        await tester.pump(const Duration(seconds: 1));
        await pumpUntilWorker(
          tester,
          () => f.calls.any(
            (c) =>
                c.method == 'headerHint' &&
                (c.arguments as Map)['message'] == clearLabel,
          ),
        );
        expect(
          (f.calls.lastWhere((call) => call.method == 'headerHint').arguments
              as Map)['message'],
          clearLabel,
        );
        await pointer.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        final close = find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Close Search',
        );
        final beforeCloseHover = f.calls.length;
        await pointer.moveTo(tester.getCenter(close));
        await tester.pump(const Duration(seconds: 1));
        await pumpUntilWorker(
          tester,
          () => f.calls
              .skip(beforeCloseHover)
              .any(
                (c) =>
                    c.method == 'headerHint' &&
                    (c.arguments as Map)['message'] == 'Close Search',
              ),
        );
        final closeHint =
            f.calls
                    .skip(beforeCloseHover)
                    .firstWhere(
                      (c) =>
                          c.method == 'headerHint' &&
                          (c.arguments as Map)['message'] == 'Close Search',
                    )
                    .arguments
                as Map;
        expect(closeHint['message'], 'Close Search');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          f.calls
              .where((c) => c.method == 'hideHeaderHint')
              .map((c) => c.arguments),
          contains(closeHint['id']),
        );
        expect(find.text('Close Search'), findsNothing);
        expect(f.sidebar.open, true);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'legacy Notebook destination opens Annotations and retains book properties',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/notebook/${f.state.bookId}');
        expect(f.sidebar.panel, BookSidebarPanel.annotations);
        await mainMenuSelect(
          tester,
          'Book Properties',
          tooltip: 'Book Actions',
        );
        await pumpUntilWorker(
          tester,
          () => find.byType(BusyBooksDialogShell).evaluate().isNotEmpty,
        );
        expect(find.text('Book Properties'), findsOneWidget);
        expect(
          tester
              .widgetList<TextField>(find.byType(TextField))
              .any((field) => field.controller?.text == f.reader.book!.title),
          true,
        );
        await tester.tap(find.widgetWithText(BusyBooksDialogButton, 'Cancel'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'narrow Book Text search runs behind its overlay and activation restores the owned surface',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.event('metadata', {'pages': 4, 'fixed': true});
      });
      try {
        final id = f.state.bookId!;
        await mountHeaderApplication(tester, f, '/read/$id');
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        final before = f.dispatches
            .where((d) => d['action'] == 'search')
            .length;
        await runWorkerAction(
          tester,
          () => f.searchController.open(
            category: BookSearchCategory.bookText,
            query: 'library',
          ),
        );
        await pumpUntilWorker(
          tester,
          () =>
              f.dispatches.where((d) => d['action'] == 'search').length >
              before,
        );
        expect(f.state.surfaceVisible, false);
        expect(f.reader.interactive, false);
        expect(f.reader.canSearch, true);
        final query = f.dispatches.lastWhere(
          (d) => d['action'] == 'search',
        )['queryId'];
        await runWorkerAction(tester, () async {
          await f.event('match', {
            'queryId': query,
            'anchor': {'page': 2},
            'excerpt': 'library location',
          });
          await f.event('searchDone', {'queryId': query});
        });
        await tester.tap(find.text('library location'));
        await pumpUntilWorker(
          tester,
          () => f.dispatches.any(
            (d) => d['action'] == 'goto' && d['anchor']['page'] == 2,
          ),
        );
        expect(f.search.active, false);
        expect(f.sidebar.open, false);
        expect(f.state.surfaceVisible, true);
        expect(f.reader.interactive, true);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  test(
    'a delayed native search cancellation cannot cancel a newer query',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      final entered = Completer<void>(), proceed = Completer<void>();
      try {
        f.reader.search('old query');
        final cancellation = f.reader.searchRevision + 1;
        f.onDispatch = (command) async {
          if (command['action'] == 'cancelSearch' &&
              command['queryId'] == cancellation) {
            entered.complete();
            await proceed.future;
          }
        };
        final cancelling = f.reader.cancelSearch();
        await entered.future;
        f.reader.search('new query');
        proceed.complete();
        await cancelling;
        expect(f.state.query, 'new query');
        expect(f.state.searchStatus, 'searching');
        expect(f.state.searching, true);
      } finally {
        if (!proceed.isCompleted) proceed.complete();
        f.onDispatch = null;
        await f.dispose();
      }
    },
  );

  test('book-scoped search cancels generations and remains data-backed after reader close', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.openSelectionNote();
      await f.reader.highlight(note: 'A needle in the notebook');
      await f.event('location', {
        'anchor': {'page': 0},
      });
      await f.reader.toggleBookmark(note: 'A bookmark to revisit');
      final id = f.state.bookId!, search = f.searchController;
      await f.sidebarController.selectPanel(BookSidebarPanel.annotations);
      await search.open(
        category: BookSearchCategory.annotations,
        query: 'needle',
      );
      await waitForReader(
        () => !f.container.read(bookSearchSessionProvider).loading,
      );
      final previous = f.container.read(bookSearchSessionProvider);
      expect(previous.results.single, isA<AnnotationSearchResult>());
      await search.open(
        category: BookSearchCategory.bookmarks,
        query: 'revisit',
      );
      await waitForReader(
        () => !f.container.read(bookSearchSessionProvider).loading,
      );
      expect(
        search.accepts(previous.results.single, previous.generation),
        false,
      );
      expect(
        (f.container.read(bookSearchSessionProvider).results.single
                as AnnotationSearchResult)
            .annotation
            .kind,
        AnnotationKind.bookmark,
      );
      await f.reader.close();
      await search.open(
        category: BookSearchCategory.annotations,
        query: 'needle',
      );
      await waitForReader(
        () => !f.container.read(bookSearchSessionProvider).loading,
      );
      expect(f.container.read(bookSearchSessionProvider).results, hasLength(1));
      search.query('obsolete');
      search.query('new query');
      search.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(f.container.read(bookSearchSessionProvider).results, isEmpty);
      expect(
        f.container.read(bookSidebarProvider(id)).panel,
        BookSidebarPanel.annotations,
      );
      f.container.read(appRouterProvider).go('/');
      expect(
        search.accepts(previous.results.single, previous.generation),
        false,
      );
    } finally {
      await f.dispose();
    }
  });
}
