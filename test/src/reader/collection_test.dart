import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/busybooks_glyphs.dart';
import 'package:busybooks/src/app/busybooks_search_field.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/linux/linux_page_frame.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/library/application/collection_view_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/presentation/collection_screen.dart';
import 'package:busybooks/src/reading/presentation/reader_screen.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/search/book_search_widgets.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

class HeldCollectionRefresh extends AnnotationStoreGate {
  HeldCollectionRefresh(super.inner);
  final release = Completer<void>();
  bool hold = false;
  bool rejectAvailability = false;
  int refreshes = 0;
  @override
  Future<T> execute<T>(StoreRequest<T> request) async {
    if (request is CheckAvailability && rejectAvailability) {
      throw StateError('private database diagnostic');
    }
    if (request case OpenCollection(recordRecent: false) when hold) {
      refreshes++;
      await release.future;
    }
    return super.execute(request);
  }
}

void main() {
  testWidgets(
    'availability retry checks only files and keeps the collection open',
    (tester) async {
      late ReaderFixture f;
      late HeldCollectionRefresh gate;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          wrapStore: (s) => gate = HeldCollectionRefresh(s),
        );
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        final path = f.reader.book!.path;
        await workspace.createCollection('File checks');
        gate.rejectAvailability = true;
        await workspace.addBooks([path]);
      });
      try {
        await mountHeaderApplication(tester, f, '/workspace');
        final banner = find.byKey(const ValueKey('availability-failure'));
        expect(banner, findsOneWidget);
        expect(
          find.textContaining('private database diagnostic'),
          findsNothing,
        );
        final before = f.container.read(workspaceControllerProvider);
        expect(before.books.single.source.status, BookAvailability.unverified);
        gate.rejectAvailability = false;
        gate.calls.clear();
        await tester.tap(
          find.descendant(of: banner, matching: find.text('Retry')),
        );
        await pumpUntilWorker(
          tester,
          () => f.container
              .read(workspaceControllerProvider)
              .books
              .single
              .available,
        );
        final after = f.container.read(workspaceControllerProvider);
        expect(after.workspace, same(before.workspace));
        expect(after.recent, same(before.recent));
        expect(gate.calls, contains(CheckAvailability));
        expect(gate.calls, isNot(contains(OpenCollection)));
        expect(banner, findsNothing);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  testWidgets(
    'a visible cover reuses its image bytes until the cover changes',
    (tester) async {
      final png = File('assets/branding/busybooks_logo.png').readAsBytesSync();
      final cover = 'data:image/png;base64,${base64Encode(png)}';
      Future<void> show(String title, String? image) => tester.pumpWidget(
        MaterialApp(
          home: BookCover(
            book: Book({
              'id': 'one',
              'format': 'pdf',
              'title': title,
              'cover': image,
            }),
          ),
        ),
      );
      MemoryImage memory() {
        final provider =
            tester.widget<Image>(find.byType(Image)).image as ResizeImage;
        return provider.imageProvider as MemoryImage;
      }

      await show('Initial', cover);
      final bytes = memory().bytes;
      await show('Edited', cover);
      expect(memory().bytes, same(bytes));
      await show('Removed', null);
      expect(find.byType(Image), findsNothing);
      await show('Restored', cover);
      expect(memory().bytes, isNot(same(bytes)));
    },
  );

  testWidgets(
    'collection menus expose current reading status, disabled Refresh and effective accelerators',
    (tester) async {
      late ReaderFixture f;
      late HeldCollectionRefresh gate;
      late String active;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          wrapStore: (s) => gate = HeldCollectionRefresh(s),
        );
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        final original = f.reader.book!;
        await workspace.createCollection('Menu collection');
        active = original.id;
        await workspace.addBooks([
          original.path,
          p.absolute('test/fixtures/long.pdf'),
        ]);
        await workspace.setReadingStatus(active, ReadingStatus.unread);
        await f.container.read(appSettingsControllerProvider.notifier).update({
          'grid': false,
          'shortcuts': {
            BusyBooksCommandIds.refreshWorkspace: const BusyBooksKeyBinding(
              LogicalKeyboardKey.f6,
            ).toJson(),
            BusyBooksCommandIds.closeWorkspace: const BusyBooksKeyBinding(
              LogicalKeyboardKey.keyE,
              control: true,
            ).toJson(),
          },
        });
      });
      try {
        await mountHeaderApplication(tester, f, '/workspace');
        final view = find.byType(BusyBooksSidebarNavigation);
        final listToggle = headerButton('Cover grid');
        expect(
          find.descendant(
            of: listToggle,
            matching: find.byIcon(BusyBooksGlyphs.gridView),
          ),
          findsOneWidget,
        );
        await tester.tap(listToggle);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: headerButton('Compact list'),
            matching: find.byIcon(BusyBooksGlyphs.listView),
          ),
          findsOneWidget,
        );
        await tester.tap(headerButton('Compact list'));
        await tester.pumpAndSettle();
        final book = find.byWidgetPredicate(
          (widget) => widget is BookRow && widget.book.id == active,
        );
        final more = find.descendant(
          of: book,
          matching: find.byTooltip('More Actions'),
        );
        expect(
          find.descendant(
            of: more,
            matching: find.byIcon(BusyBooksGlyphs.menuVertical),
          ),
          findsOneWidget,
        );
        final before = await chooseNativeMenu(
          tester,
          more,
          'Finished',
          settle: false,
        );
        Map entry(List<Map> entries, String label) =>
            entries.singleWhere((entry) => entry['label'] == label);
        for (final label in ['Unread', 'Reading', 'Finished']) {
          expect(entry(before, label)['checkable'], true);
          expect(entry(before, label)['mutuallyExclusive'], true);
          expect(entry(before, label)['selected'], label == 'Unread');
        }
        await pumpUntilWorker(
          tester,
          () =>
              f.container
                  .read(workspaceControllerProvider)
                  .bookById(active)
                  ?.reading
                  .status ==
              ReadingStatus.finished,
        );
        final after = await chooseNativeMenu(tester, more, null);
        expect(entry(after, 'Finished')['selected'], true);
        expect(entry(after, 'Unread')['selected'], false);

        final collection = find.byTooltip('Collection Actions');
        expect(
          find.descendant(
            of: collection,
            matching: find.byIcon(BusyBooksGlyphs.collectionActions),
          ),
          findsOneWidget,
        );
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        gate.hold = true;
        final refresh = workspace.refreshWorkspace();
        await pumpUntilWorker(tester, () => gate.refreshes == 1, settle: false);
        final blocked = await chooseNativeMenu(
          tester,
          collection,
          null,
          settle: false,
        );
        expect(entry(blocked, 'Refresh')['enabled'], false);
        expect(entry(blocked, 'Refresh')['gtkAccelerator'], 'F6');
        expect(
          entry(blocked, 'Close Collection')['gtkAccelerator'],
          '<Primary>e',
        );
        gate.release.complete();
        await runWorkerAction(tester, () => refresh);
        final ready = await chooseNativeMenu(tester, collection, null);
        expect(entry(ready, 'Refresh')['enabled'], true);
        expect(view, findsOneWidget);

        final data = f.container.read(workspaceControllerProvider);
        final other = data.books.singleWhere((book) => book.id != active).id;
        final browsing = collectionViewProvider(data.workspace!.id);
        f.container.read(browsing.notifier).update(selectedBook: other);
        await runWorkerAction(
          tester,
          () => f.sidebarController.selectPanel(BookSidebarPanel.books),
        );
        f.container.read(appRouterProvider).go('/read/$active');
        await pumpUntilWorker(
          tester,
          () => find.byType(ReadingContent).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        for (final id in [active, other]) {
          final row = find.byKey(ValueKey(id));
          expect(tester.widget<BookRow>(row).selected, id == active);
          expect(
            tester.getSemantics(row).flagsCollection.isSelected,
            id == active ? Tristate.isTrue : Tristate.isFalse,
          );
          expect(tester.getRect(row).left, BusyBooksInsets.sidebarList.left);
        }
        expect(f.container.read(browsing).selectedBook, other);
      } finally {
        if (!gate.release.isCompleted) gate.release.complete();
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'Home and Collection share the desktop choice and dismiss only the narrow overlay',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        final original = f.reader.book!;
        await workspace.createCollection('Adaptive collection');
        await workspace.addBooks([original.path]);
      });
      try {
        await mountHeaderApplication(tester, f, '/');
        final frame = find.byType(LinuxPageFrame);
        final settings = f.container.read(
          appSettingsControllerProvider.notifier,
        );
        void sidebarIs(bool visible, {String key = 'F9'}) {
          expect(tester.widget<LinuxPageFrame>(frame).sidebarExpanded, visible);
          final label = visible ? 'Hide Sidebar' : 'Show Sidebar';
          final toggle = headerButton(label);
          final iconButton = find
              .descendant(of: toggle, matching: find.byType(IconButton))
              .first;
          expect(tester.getSemantics(iconButton).label, label);
          expect(tester.getSemantics(iconButton).hint, key);
          expect(
            tester.getSemantics(iconButton).flagsCollection.isSelected,
            visible ? Tristate.isTrue : isNot(Tristate.isTrue),
          );
        }

        sidebarIs(true);
        expect(headerButton('Open Book'), findsNothing);
        await tester.tap(headerButton('Hide Sidebar'));
        await tester.pumpAndSettle();
        sidebarIs(false);
        expect(
          f.container.read(appSettingsControllerProvider).workspaceSidebarOpen,
          false,
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksSearchFocusNode>(),
        );
        expect(f.search.category, BookSearchCategory.books);
        sidebarIs(true);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        sidebarIs(false);

        await tester.sendKeyEvent(LogicalKeyboardKey.f9);
        await tester.pumpAndSettle();
        sidebarIs(true);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        await tester.tap(headerButton('Close Search'));
        await tester.pumpAndSettle();
        sidebarIs(true);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksSearchFocusNode>(),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.f9);
        await tester.pumpAndSettle();
        sidebarIs(false);
        expect(f.search.active, false);

        await runWorkerAction(
          tester,
          () => settings.update({
            'shortcuts': {
              BusyBooksCommandIds.sidebar: const BusyBooksKeyBinding(
                LogicalKeyboardKey.f8,
              ).toJson(),
            },
          }),
        );
        sidebarIs(false, key: 'F8');
        await tester.sendKeyEvent(LogicalKeyboardKey.f8);
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        f.container.read(appRouterProvider).go('/workspace');
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        final sidebar = find.byType(BusyBooksSidebarNavigation);
        final filters = find.descendant(
          of: sidebar,
          matching: find.byType(BusyBooksSidebarNavigationTile),
        );
        for (final filter in filters.evaluate().toList()) {
          final tile = filter.widget as BusyBooksSidebarNavigationTile;
          final row = find.byWidget(tile);
          expect(tester.getRect(row).left, BusyBooksInsets.sidebarList.left);
          expect(
            tester.getRect(row).right,
            BusyBooksSizes.sidebarWidth - BusyBooksInsets.sidebarList.right,
          );
        }
        final unread = find.descendant(
          of: sidebar,
          matching: find.text('Unread'),
        );
        await tester.tap(unread);
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');

        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        expect(tester.widget<LinuxPageFrame>(frame).sidebarOverlay, true);
        sidebarIs(false, key: 'F8');
        expect(tester.getRect(find.byType(CollectionScreen)).width, 540);
        await tester.sendKeyEvent(LogicalKeyboardKey.f9);
        await tester.pumpAndSettle();
        sidebarIs(false, key: 'F8');
        await tester.sendKeyEvent(LogicalKeyboardKey.f8);
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        await tester.tap(unread);
        await tester.pumpAndSettle();
        sidebarIs(false, key: 'F8');
        await tester.tap(headerButton('Show Sidebar'));
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.f8);
        await tester.pumpAndSettle();
        sidebarIs(false, key: 'F8');
        expect(f.search.active, false);
        await tester.tap(headerButton('Show Sidebar'));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(530, 350));
        await tester.pumpAndSettle();
        sidebarIs(false, key: 'F8');
        tester.view.physicalSize = const Size(1200, 850);
        await tester.pumpAndSettle();
        sidebarIs(true, key: 'F8');
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'reader F9 and custom bindings hide Search and its underlying sidebar in one action',
    (tester) async {
      late ReaderFixture f;
      final nativeWindow = HeaderWindow();
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: nativeWindow),
        );
        await f.checkedEvent('location', {
          'anchor': {'page': 0, 'y': .2},
        });
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final session = f.reader.sessionId;
        final position = f.state.location;
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        await tester.tap(headerButton('Show Sidebar'));
        await tester.pumpAndSettle();
        expect(f.sidebar.open, true);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksSearchFocusNode>(),
        );
        await press(LogicalKeyboardKey.f11);
        expect(nativeWindow.fullScreen, true);
        expect(f.search.active, true);
        await press(LogicalKeyboardKey.escape);
        expect(f.sidebar.open, true);
        expect(f.search.active, false);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        await press(LogicalKeyboardKey.f9);
        await pumpUntilWorker(
          tester,
          () => !f.search.active && !f.sidebar.open,
        );
        expect(headerButton('Show Sidebar'), findsOneWidget);

        await runWorkerAction(
          tester,
          () =>
              f.container.read(appSettingsControllerProvider.notifier).update({
                'shortcuts': {
                  BusyBooksCommandIds.sidebar: const BusyBooksKeyBinding(
                    LogicalKeyboardKey.f8,
                  ).toJson(),
                },
              }),
        );
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        await press(LogicalKeyboardKey.f8);
        expect(f.sidebar.open, true);
        expect(f.state.surfaceVisible, false);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        await tester.tap(headerButton('Hide Sidebar'));
        await pumpUntilWorker(
          tester,
          () => !f.search.active && !f.sidebar.open && f.state.surfaceVisible,
        );
        expect(f.state.surfaceVisible, true);
        expect(f.state.location, position);
        expect(f.reader.sessionId, session);
        expect(find.byTooltip('Show Sidebar (F8)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'unified collection search preserves ordinary browsing and header memory',
    (tester) async {
      late ReaderFixture f;
      late String collectionId, browsingFilter;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.container.read(appSettingsControllerProvider.notifier).update({
          'grid': false,
        });
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        final original = f.reader.book!;
        await workspace.createCollection('Search collection');
        collectionId = f.container
            .read(workspaceControllerProvider)
            .workspace!
            .id;
        await workspace.addBooks([original.path]);
        browsingFilter = f.container
            .read(workspaceControllerProvider)
            .books
            .single
            .reading
            .status
            .name;
        f.container
            .read(collectionViewProvider(collectionId).notifier)
            .update(
              filter: browsingFilter,
              sort: 'author',
              selectedBook: f.reader.book!.id,
            );
      });
      try {
        await mountHeaderApplication(tester, f, '/workspace');
        expect(find.byType(BusyBooksSearchField), findsNothing);
        await runWorkerAction(
          tester,
          () =>
              appCommands(tester).execute(BusyBooksCommandIds.searchCollection),
        );
        expect(f.search.category, BookSearchCategory.books);
        expect(f.search.scope.id, collectionId);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is BusyBooksPopupSelector<BookSearchScope> &&
                w.label == 'Search collection',
          ),
          findsOneWidget,
        );

        expect(find.byType(BusyBooksSearchField), findsOneWidget);
        expect(find.text('Enter text to search.'), findsOneWidget);
        final field = find.descendant(
          of: find.byType(BusyBooksSearchField),
          matching: find.byType(TextField),
        );
        await tester.enterText(field, 'no such stored book');
        await runWorkerAction(tester, () async {
          await f.searchController.submit();
        });
        expect(f.search.results, isEmpty);
        f.searchController.close();
        await tester.pumpAndSettle();
        expect(find.byType(BusyBooksSearchField), findsNothing);
        final browsing = f.container.read(collectionViewProvider(collectionId));
        expect(browsing.filter, browsingFilter);
        expect(browsing.sort, 'author');
        expect(browsing.selectedBook, f.reader.book!.id);
        expect(find.byType(BookRow), findsOneWidget);
        await tester.tap(headerButton('Search'));
        await tester.pump();
        expect(f.search.category, BookSearchCategory.books);
        expect(f.search.query, 'no such stored book');
        expect(f.search.scope.id, collectionId);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'repeated Ctrl F opens book search from a legacy destination and restores the last category',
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
        for (var i = 0; i < 2; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await pumpUntilWorker(tester, () => f.search.active);
          expect(f.search.category, BookSearchCategory.bookText);
          expect(f.search.scope.id, f.state.bookId);
          expect(
            FocusManager.instance.primaryFocus,
            isA<BusyBooksSearchFocusNode>(),
          );
        }
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'あ',
            selection: TextSelection.collapsed(offset: 1),
            composing: TextRange(start: 0, end: 1),
          ),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        expect(f.search.active, true);
        expect(f.search.query, 'あ');
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'あ',
            selection: TextSelection.collapsed(offset: 1),
          ),
        );
        await runWorkerAction(
          tester,
          () => f.searchController.open(category: BookSearchCategory.bookmarks),
        );
        expect(f.search.results, isEmpty);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        expect(f.search.active, false);
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        expect(f.search.category, BookSearchCategory.bookmarks);
        expect(find.byType(BusyBooksSearchField), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'Home exposes saved categories with a single query and Actions grouped catalog',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/');
        await tester.tap(headerButton('Search'));
        await tester.pumpAndSettle();
        expect(f.searchController.categories, [
          BookSearchCategory.annotations,
          BookSearchCategory.bookmarks,
          BookSearchCategory.books,
          BookSearchCategory.recent,
          BookSearchCategory.actions,
        ]);
        expect(f.search.results, isEmpty);
        expect(find.byType(BusyBooksSearchField), findsOneWidget);
        await runWorkerAction(
          tester,
          () => appCommands(tester).execute(BusyBooksCommandIds.commandPalette),
        );
        expect(f.search.results, isNotEmpty);
        expect(
          f.search.results.every((r) => r is BookActionSearchResult),
          true,
        );
        expect(find.byType(BookSearchResultList), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
}
