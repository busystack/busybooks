import 'dart:async';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/busybooks_glyphs.dart';
import 'package:busybooks/src/app/linux/linux_header_style.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/platform/gtk_header_icon_service.dart';
import 'package:busybooks/src/reading/presentation/reader_panel.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  testWidgets(
    'publication sidebar uses the reference selector and expandable destination tree',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('text.pdf');
        await f.event('metadata', {
          'pages': 3,
          'labels': ['i', '67', '68'],
          'fixed': true,
          'toc': [
            {
              'id': 'outline:0',
              'label': 'Front matter',
              'depth': 0,
              'href': '',
            },
            {
              'id': 'outline:0.0',
              'label': 'Contents',
              'depth': 1,
              'href': '1',
              'anchor': {
                'page': 1,
                'point': [0, 700],
              },
            },
            {
              'id': 'outline:0.1',
              'label': 'Contents',
              'depth': 1,
              'href': '1',
              'anchor': {
                'page': 1,
                'point': [0, 300],
              },
            },
          ],
        });
        f.sidebarController.selectPanel(BookSidebarPanel.outline);
      });
      try {
        await tester.pumpWidget(sidebarApplication(f));
        await tester.pumpAndSettle();
        expect(find.text('Contents'), findsNWidgets(2));
        final tree = find.byKey(ValueKey('outline-tree-${f.state.bookId}'));
        expect(
          find.descendant(of: tree, matching: find.byIcon(BusyBooksGlyphs.tag)),
          findsNothing,
        );
        final groupTitle = find.descendant(
          of: find.byKey(const ValueKey('outline-row-outline:0')),
          matching: find.text('Front matter'),
        );
        final childTitle = find.descendant(
          of: find.byKey(const ValueKey('outline-row-outline:0.0')),
          matching: find.text('Contents'),
        );
        expect(
          tester.getRect(childTitle).left - tester.getRect(groupTitle).left,
          BusyBooksSizes.sidebarTreeDepthIndent,
        );
        final childText = tester.widget<Text>(childTitle);
        expect(childText.maxLines, 1);
        expect(childText.overflow, TextOverflow.ellipsis);
        final before = f.dispatches.where((c) => c['action'] == 'goto').length;
        final disclosure = find.byKey(
          const ValueKey('outline-disclosure-outline:0'),
        );
        expect(disclosure, findsOneWidget);
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
        expect(find.text('Contents'), findsNothing);
        expect(f.dispatches.where((c) => c['action'] == 'goto').length, before);
        await runWorkerAction(
          tester,
          () => f.event('location', {
            'tocId': 'outline:0.1',
            'anchor': {
              'page': 1,
              'point': [0, 250],
            },
          }),
        );
        expect(find.text('Contents'), findsNothing);
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('outline-row-outline:0.1')));
        await pumpUntilWorker(
          tester,
          () =>
              f.dispatches.where((d) => d['action'] == 'goto').length > before,
        );
        expect(f.dispatches.lastWhere((c) => c['action'] == 'goto')['anchor'], {
          'page': 1,
          'point': [0, 300],
        });
        final pointerRow = find.byKey(
          const ValueKey('outline-row-outline:0.1'),
        );
        Finder ring(Finder row) => find.descendant(
          of: row,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).border != null,
          ),
        );
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'Publication outline',
        );
        expect(ring(pointerRow), findsNothing);
        expect(f.sidebar.focusedOutline, 'outline:0.1');
        expect(
          tester.getRect(pointerRow).left,
          BusyBooksInsets.sidebarList.left,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(f.sidebar.focusedOutline, 'outline:0.0');
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'Publication outline',
        );
        final keyboardRow = find.byKey(
          const ValueKey('outline-row-outline:0.0'),
        );
        expect(ring(keyboardRow), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await pumpUntilWorker(
          tester,
          () =>
              f.dispatches.lastWhere(
                (c) => c['action'] == 'goto',
              )['anchor']['point'][1] ==
              700,
        );
        final menu = find.byKey(const ValueKey('reader-sidebar-view-menu'));
        expect(menu, findsOneWidget);
        final entries = await chooseNativeMenu(tester, menu, 'Outline');
        expect(
          entries.map((e) => e['label']),
          containsAll(['Outline', 'Thumbnails']),
        );
        expect(entries.any((e) => e['label'] == 'Books'), isFalse);
        expect((f.sidebar.open || f.search.active), isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );
  for (final origin in [
    'individual',
    'collection-book',
    'notebook',
    'collection',
  ]) {
    testWidgets(
      'home header real application returns $origin to Home without changing reading data',
      (tester) async {
        late ReaderFixture f;
        String? collectionId;
        late String annotationId;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          );
          await f.checkedEvent('location', {
            'anchor': {'page': 0, 'y': .25},
            'progress': .25,
          });
          await f.reader.toggleBookmark(note: 'Preserved personal note');
          await f.reader.flush();
          annotationId = f.reader.annotations.single.id;
          if (origin.startsWith('collection')) {
            final workspace = f.container.read(
              workspaceControllerProvider.notifier,
            );
            final original = f.reader.book!;
            await workspace.createCollection('Home navigation fixture');
            await workspace.addBooks([original.path]);
            collectionId = f.container
                .read(workspaceControllerProvider)
                .workspace!
                .id;
          }
        });
        final id = f.state.bookId!;
        final route = origin == 'collection'
            ? '/workspace'
            : origin == 'notebook'
            ? '/notebook/$id'
            : '/read/$id';
        try {
          await mountHeaderApplication(tester, f, route);
          final home = headerButton('Home');
          expect(home, findsOneWidget);
          expect(
            tester.widget<BusyBooksHeaderIconButton>(home).icon,
            BusyBooksGlyphs.home,
          );
          expect(
            find.descendant(
              of: home,
              matching: find.byIcon(BusyBooksGlyphs.home),
            ),
            findsOneWidget,
          );
          expect(BusyBooksLinuxHeaderIcon.home.gtkNames, ['go-home-symbolic']);
          if (origin != 'collection') {
            final sidebar = find.byKey(const ValueKey('book-sidebar-toggle'));
            final previous = find.byKey(const ValueKey('reader-previous'));
            final next = find.byKey(const ValueKey('reader-next'));
            final location = find.byKey(const ValueKey('reader-location'));
            final order = [sidebar, home, previous, location, next];
            for (var i = 1; i < order.length; i++) {
              expect(
                tester.getRect(order[i]).left -
                    tester.getRect(order[i - 1]).right,
                BusyBooksSpacing.headerInset,
              );
            }
            expect(find.byIcon(BusyBooksGlyphs.back), findsOneWidget);
            expect(
              find.descendant(
                of: previous,
                matching: find.byIcon(BusyBooksGlyphs.back),
              ),
              findsOneWidget,
            );
            final leading = find
                .ancestor(
                  of: location,
                  matching: find.byType(BusyBooksLinuxHeaderControlGroup),
                )
                .first;
            expect(
              tester
                  .widget<BusyBooksLinuxHeaderControlGroup>(leading)
                  .children
                  .length,
              5,
            );
          } else {
            expect(find.byKey(const ValueKey('reader-previous')), findsNothing);
            expect(find.byKey(const ValueKey('reader-next')), findsNothing);
          }
          await tester.tap(home);
          final router = f.container.read(appRouterProvider);
          await pumpUntilWorker(
            tester,
            () => router.routeInformationProvider.value.uri.path == '/',
          );
          expect(headerButton('Home'), findsNothing);
          for (final action in [
            'Open Book',
            'Create Collection',
            'Open Collection',
          ]) {
            expect(find.text(action), findsWidgets);
          }
          expect(find.text('Recent'), findsOneWidget);
          expect(
            f.container.read(workspaceControllerProvider).workspace,
            isNull,
          );
          await runWorkerAction(tester, () async {
            final book = await f.store.execute(LoadBook(id));
            expect(book.anchor, {'page': 0, 'y': .25});
            final records = await f.store.execute(LoadAnnotations(id));
            expect(records.single.id, annotationId);
            expect(records.single.note, 'Preserved personal note');
            if (collectionId != null) {
              final saved = await f.store.execute(
                OpenCollection(collectionId!, recordRecent: false),
              );
              expect(saved.books.single.id, id);
            }
            expect(
              (await f.store.execute(const LoadSnapshot())).recent,
              isNotEmpty,
            );
          });
          expect(tester.takeException(), isNull);
        } finally {
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }
  for (final fails in [false, true]) {
    testWidgets(
      'home header pending note ${fails ? 'failure and retry' : 'success'} protects input and repeated navigation',
      (tester) async {
        late ReaderFixture f;
        late AnnotationStoreGate gate;
        await runWorkerAction(tester, () async {
          (f, gate) = await createBookmarkReader();
          await f.reader.toggleBookmark(note: 'Saved baseline');
        });
        final id = f.state.bookId!, annotation = f.reader.annotations.single;
        try {
          await mountHeaderApplication(tester, f, '/read/$id');
          gate.entered = Completer<void>();
          gate.proceed = Completer<void>();
          gate.failAfterProceed = fails;
          await runWorkerAction(tester, () async {
            f.notes.edit(annotation, 'Protected newest note');
            unawaited(f.notes.save(annotation.id).catchError((Object _) {}));
          });
          await pumpUntilWorker(tester, () => gate.entered!.isCompleted);
          final closeCount = f.calls.where((c) => c.method == 'close').length;
          final action = tester
              .widget<BusyBooksHeaderIconButton>(headerButton('Home'))
              .onPressed!;
          action();
          action();
          await tester.pump();
          final router = f.container.read(appRouterProvider);
          expect(router.routeInformationProvider.value.uri.path, '/read/$id');
          expect(f.drafts.drafts[annotation.id]!.text, 'Protected newest note');
          gate.proceed!.complete();
          if (fails) {
            await pumpUntilWorker(
              tester,
              () => find.text('Error').evaluate().isNotEmpty,
            );
            expect(router.routeInformationProvider.value.uri.path, '/read/$id');
            expect(
              f.drafts.drafts[annotation.id]!.text,
              'Protected newest note',
            );
            await closeActionError(tester);
            await tester.pumpAndSettle();
            expect(find.text('Error'), findsNothing);
            gate.failAfterProceed = false;
            await tester.tap(headerButton('Home'));
          }
          await pumpUntilWorker(
            tester,
            () => router.routeInformationProvider.value.uri.path == '/',
          );
          await runWorkerAction(
            tester,
            () => f.container
                .read(workspaceControllerProvider.notifier)
                .navigate(() async {}),
          );
          expect(
            f.calls.where((c) => c.method == 'close').length - closeCount,
            1,
          );
          await runWorkerAction(tester, () async {
            final records = await f.store.execute(LoadAnnotations(id));
            expect(records.length, 1);
            expect(records.single.note, 'Protected newest note');
          });
          expect(f.drafts.drafts, isEmpty);
        } finally {
          if (gate.proceed != null && !gate.proceed!.isCompleted) {
            gate.proceed!.complete();
          }
          gate.failAfterProceed = false;
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }
  for (final mode in [
    'printed PDF',
    'Roman PDF',
    'unlabelled PDF',
    'empty-label PDF',
    'reflowable EPUB',
    'fixed EPUB',
  ]) {
    testWidgets('home header read-only location for $mode', (tester) async {
      late ReaderFixture f;
      final pdf = mode.endsWith('PDF');
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          pdf
              ? 'text.pdf'
              : mode.startsWith('fixed')
              ? 'fixed-layout.epub'
              : 'reflowable.epub',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.checkedEvent('metadata', {
          'pages': mode == 'printed PDF' ? 322 : 3,
          'labels': mode == 'printed PDF'
              ? List.generate(322, (i) => '${i - 25}')
              : mode == 'Roman PDF'
              ? ['i', 'ii', '1']
              : mode == 'empty-label PDF'
              ? ['', '', '']
              : <String>[],
          'fixed': mode != 'reflowable EPUB',
        });
        await f.checkedEvent('location', {
          'anchor': pdf
              ? {'page': mode == 'printed PDF' ? 48 : 1}
              : {'cfi': 'epubcfi(/6/2!/4/2/1:0)'},
          'progress': .42,
          if (mode == 'fixed EPUB') 'printPage': '23',
        });
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final location = find.byKey(const ValueKey('reader-location'));
        final label = switch (mode) {
          'printed PDF' => '23',
          'Roman PDF' => 'ii',
          'unlabelled PDF' || 'empty-label PDF' => '2',
          'fixed EPUB' => '23',
          _ => '42%',
        };
        expect(tester.widget<Text>(location).data, label);
        expect(tester.getSize(location).width, lessThanOrEqualTo(132));
        final locationBefore = f.state.location;
        expect(
          find.ancestor(of: location, matching: find.byType(TextButton)),
          findsNothing,
        );
        expect(
          find.ancestor(of: location, matching: find.byType(Tooltip)),
          findsNothing,
        );
        for (final width in [1200.0, 1000.0]) {
          tester.view.physicalSize = Size(width, 850);
          await tester.pumpAndSettle();
          await tester.tap(location, warnIfMissed: false);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(find.byType(ReaderInformationPanel), findsNothing);
          expect(f.state.location, locationBefore);
        }
        await runWorkerAction(
          tester,
          () => f.checkedEvent('navigation', {
            'previous': false,
            'next': true,
            'back': true,
          }),
        );
        final previous = find.byKey(const ValueKey('reader-previous'));
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(previous).onPressed,
          isNull,
        );
        expect(
          tester
              .widget<BusyBooksLinuxHeaderIconButton>(
                find.byKey(const ValueKey('reader-next')),
              )
              .onPressed,
          isNotNull,
        );
        expect(f.state.canBack, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    });
  }
}
