import 'dart:async';

import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/busybooks_glyphs.dart';
import 'package:busybooks/src/app/busybooks_main_menu.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keymap_controller.dart';
import 'package:busybooks/src/app/linux/linux_header_style.dart';
import 'package:busybooks/src/app/linux/linux_window_host.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/app/shortcut_capture.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/book_workspace/presentation/book_header.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/platform/gtk_header_icon_service.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/presentation/reader_screen.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

class _OpenPicker extends FileSelectorPlatform {
  int opens = 0;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    return null;
  }
}

void main() {
  Future<ReaderFixture> mountWithShortcut(
    WidgetTester tester,
    String command,
    BusyBooksKeyBinding binding,
  ) async {
    late ReaderFixture f;
    await runWorkerAction(tester, () async {
      f = await ReaderFixture.create(
        'text.pdf',
        windowControls: WindowControlService(nativeWindow: HeaderWindow()),
      );
      final update = await f.container
          .read(keymapControllerProvider.notifier)
          .update(command, binding, expected: const {});
      expect(update.status, KeymapUpdateStatus.saved);
    });
    await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
    await pumpUntilWorker(tester, () => f.reader.interactive);
    return f;
  }

  testWidgets(
    'Ctrl+Home opens the file picker once from Flutter and publication focus',
    (tester) async {
      final previous = FileSelectorPlatform.instance;
      final picker = _OpenPicker();
      FileSelectorPlatform.instance = picker;
      addTearDown(() => FileSelectorPlatform.instance = previous);
      final f = await mountWithShortcut(
        tester,
        BusyBooksCommandIds.open,
        const BusyBooksKeyBinding(LogicalKeyboardKey.home, control: true),
      );
      try {
        f.nativeFocused = false;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        try {
          await tester.sendKeyEvent(LogicalKeyboardKey.home);
        } finally {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pumpAndSettle();
        expect(picker.opens, 1);

        f.nativeFocused = true;
        await runWorkerAction(tester, () async {
          await f.checkedEvent('contentFocus', {'source': 'pointer'});
          await f.checkedEvent('key', {
            'key': 'Home',
            'code': 'Home',
            'control': true,
          });
        });
        expect(picker.opens, 2);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'native shortcuts honor live mappings, capture and publication focus',
    (tester) async {
      final f = await mountWithShortcut(
        tester,
        BusyBooksCommandIds.next,
        const BusyBooksKeyBinding(LogicalKeyboardKey.numpadEnter, alt: true),
      );
      const event = {'key': 'Enter', 'code': 'NumpadEnter', 'alt': true};
      final capture = Object();
      try {
        f.acceptedDispatches.clear();
        await runWorkerAction(tester, () async {
          await f.event('navigation', {'next': true});
          f.nativeFocused = false;
          await f.event('key', event);
          f.nativeFocused = true;
          await f.event('key', {'key': 'PageDown'});
          await f.event('key', {...event, 'code': 'Enter'});
          await f.event('key', {...event, 'repeat': true});
          await f.event('key', {'key': 123});
          BusyBooksShortcutCapture.begin(
            capture,
            onCandidate: (_) {},
            onCancel: () {},
          );
          await f.event('key', event);
          await Future<void>.delayed(Duration.zero);
          BusyBooksShortcutCapture.end(capture);
        });
        int turns() =>
            f.acceptedDispatches.where((c) => c['action'] == 'next').length;
        expect(turns(), 0);
        await runWorkerAction(tester, () => f.event('key', event));
        await pumpUntilWorker(tester, () => turns() == 1);
        await runWorkerAction(tester, () async {
          await f.event('navigation', {'next': false});
          await f.event('key', event);
        });
        await tester.pump();
        expect(turns(), 1);
        expect(tester.takeException(), isNull);
      } finally {
        BusyBooksShortcutCapture.end(capture);
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'right header stale native menu and captured commands cannot bookmark a different usable book',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.checkedEvent('location', {
          'anchor': {'page': 0},
        });
      });
      final delayed = Completer<int?>();
      List<Map>? entries;
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final originalId = f.state.bookId!;
        final originalCommands = appCommands(tester);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(nativeMenuChannelName),
              (call) async {
                if (call.method == 'show') {
                  entries = nativeLeaves(
                    (call.arguments as Map)['entries'] as List,
                  );
                  return delayed.future;
                }
                return true;
              },
            );
        await tester.tap(find.byTooltip('Main Menu'));
        await pumpUntilWorker(tester, () => entries != null);
        late String replacementId;
        await runWorkerAction(tester, () async {
          replacementId =
              (await f.container
                      .read(workspaceControllerProvider.notifier)
                      .openPath(p.absolute('test/fixtures/mixed-pages.pdf')))
                  .books
                  .single
                  .id;
          f.container.read(appRouterProvider).go('/read/$replacementId');
        }, settle: false);
        await pumpUntilWorker(
          tester,
          () => f.calls.where((c) => c.method == 'open').length == 2,
          settle: false,
        );
        await runWorkerAction(tester, () async {
          await f.finishColdOpen();
          await f.checkedEvent('location', {
            'anchor': {'page': 0},
          });
        });
        expect(f.state.bookId, replacementId);
        expect(
          originalCommands[BusyBooksCommandIds.bookmark]!.canExecute,
          true,
        );
        delayed.complete(entries!.indexWhere((e) => e['label'] == 'Bookmark'));
        await tester.pumpAndSettle();
        await runWorkerAction(tester, () async {
          await originalCommands.execute(BusyBooksCommandIds.bookmark);
          await f.container.read(workspaceControllerProvider.notifier).flush();
          expect(await f.store.execute(LoadAnnotations(originalId)), isEmpty);
          expect(
            await f.store.execute(LoadAnnotations(replacementId)),
            isEmpty,
          );
        });
        expect(f.state.ready, true);
        expect(f.reader.bookmarked, false);
      } finally {
        if (!delayed.isCompleted) delayed.complete();
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'right header fallback, grouped checks and external Full Screen state are truthful',
    (tester) async {
      final native = HeaderWindow();
      final window = WindowControlService(nativeWindow: native);
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('text.pdf', windowControls: window);
        await f.checkedEvent('metadata', {'fixed': true});
        await f.checkedEvent('location', {
          'anchor': {'page': 0},
        });
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final main = find.byType(BusyBooksMainMenuButton);
        expect(
          find.descendant(of: main, matching: find.byType(Image)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: main,
            matching: find.byIcon(BusyBooksGlyphs.mainMenu),
          ),
          findsOneWidget,
        );
        // The compact layout retains the shared menu without a view selector.
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        final menus = <List<Map>>[];
        await mainMenuSelect(tester, null, snapshots: menus);
        Map item(String label) =>
            menus.last.singleWhere((e) => e['label'] == label);
        expect(
          menus.last.any(
            (e) => ['Reading', 'Notebook', 'Split'].contains(e['label']),
          ),
          isFalse,
        );
        expect(item('Full Screen')['checkable'], true);
        expect(item('Full Screen')['mutuallyExclusive'], false);
        expect(item('Full Screen')['selected'], false);
        expect(menus.last.any((e) => e['label'] == 'Bookmark'), false);
        expect(menus.last.any((e) => e['label'] == 'View Options'), false);
        expect(menus.last.any((e) => e['label'] == 'Outline'), false);
        expect(menus.last.where((e) => e['separator'] == true), isNotEmpty);
        expect(
          menus.last.any((e) => e['label'] == 'Search title, author or series'),
          false,
        );
        native.fullScreen = true;
        native.listeners.single.onWindowEnterFullScreen();
        await tester.pumpAndSettle();
        await mainMenuSelect(tester, null, snapshots: menus);
        expect(item('Full Screen')['selected'], true);
        await mainMenuSelect(tester, 'Full Screen');
        await tester.pumpAndSettle();
        expect(native.fullScreen, false);
        expect(window.isFullScreen, false);
        const binding = BusyBooksKeyBinding(
          LogicalKeyboardKey.f8,
          control: true,
          alt: true,
          shift: true,
        );
        await runWorkerAction(tester, () async {
          final result = await f.container
              .read(keymapControllerProvider.notifier)
              .update(
                BusyBooksCommandIds.fullScreen,
                binding,
                expected: f.container
                    .read(appSettingsControllerProvider)
                    .shortcutOverrides,
              );
          expect(result.status, KeymapUpdateStatus.saved);
        });
        await tester.pumpAndSettle();
        await mainMenuSelect(tester, null, snapshots: menus);
        expect(item('Full Screen')['shortcut'], binding.label);
        expect(item('Full Screen')['gtkAccelerator'], binding.gtkAccelerator);
        await runWorkerAction(
          tester,
          () => f.sidebarController.selectPanel(BookSidebarPanel.annotations),
        );
        expect(f.sidebar.panel, BookSidebarPanel.annotations);
        expect((f.sidebar.open || f.search.active), true);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  testWidgets('bookmark toolbar and Ctrl+B confirm deleting a note', (
    tester,
  ) async {
    late ReaderFixture f;
    await runWorkerAction(tester, () async {
      f = await ReaderFixture.create(
        'text.pdf',
        windowControls: WindowControlService(nativeWindow: HeaderWindow()),
      );
      await f.checkedEvent('location', {
        'anchor': {'page': 0},
      });
      await f.reader.toggleBookmark(note: 'Keep until confirmed');
    });
    try {
      await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
      final question = find.text('Delete this annotation and its note?');
      await tester.tap(headerButton('Remove Bookmark'));
      await pumpUntilWorker(tester, () => question.evaluate().isNotEmpty);
      await tester.tap(find.widgetWithText(BusyBooksDialogButton, 'Cancel'));
      await pumpUntilWorker(tester, () => !f.reader.bookmarkPending);
      expect(f.reader.annotations.single.note, 'Keep until confirmed');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await pumpUntilWorker(tester, () => question.evaluate().isNotEmpty);
      await tester.tap(find.widgetWithText(BusyBooksDialogButton, 'Delete'));
      await pumpUntilWorker(tester, () => !f.reader.bookmarkPending);
      expect(f.reader.annotations, isEmpty);
    } finally {
      await disposeHeaderApplication(tester, f);
    }
  });
  testWidgets(
    'right header bookmark failures preserve committed selection and allow safe retries',
    (tester) async {
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      await runWorkerAction(tester, () async {
        (f, gate) = await createBookmarkReader();
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        gate.failPut = true;
        await tester.tap(headerButton('Bookmark'));
        await pumpUntilWorker(
          tester,
          () => find.text('Error').evaluate().isNotEmpty,
        );
        expect(f.reader.bookmarked, false);
        expect(f.reader.bookmarkPending, false);
        expect(f.state.ready, true);
        expect(f.state.error, isNull);
        await closeActionError(tester);
        gate.failPut = false;
        await tester.tap(headerButton('Bookmark'));
        await pumpUntilWorker(tester, () => f.reader.bookmarked);
        final bookmark = f.reader.annotations.single;
        gate.failDelete = true;
        await tester.tap(headerButton('Remove Bookmark'));
        await pumpUntilWorker(
          tester,
          () => find.text('Error').evaluate().isNotEmpty,
        );
        expect(f.reader.bookmarked, true);
        expect(f.reader.bookmarkPending, false);
        await closeActionError(tester);
        gate.failDelete = false;
        await tester.tap(headerButton('Remove Bookmark'));
        await pumpUntilWorker(tester, () => !f.reader.bookmarked);
        await runWorkerAction(tester, () async {
          await f.notes.flush();
          final records = await f.store.execute(
            LoadAnnotations(bookmark.bookId),
          );
          expect(records.where((a) => a.id == bookmark.id), isEmpty);
        });
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  testWidgets(
    'right header pending bookmark suppresses keyboard and menu activation and stays with its captured book',
    (tester) async {
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      late String otherId;
      await runWorkerAction(tester, () async {
        (f, gate) = await createBookmarkReader();
        otherId =
            (await f.container
                    .read(workspaceControllerProvider.notifier)
                    .preparePath(p.absolute('test/fixtures/reflowable.epub')))
                .books
                .single
                .id;
      });
      final bookId = f.state.bookId!;
      gate.putEntered = Completer<void>();
      gate.putProceed = Completer<void>();
      try {
        await mountHeaderApplication(tester, f, '/read/$bookId');
        await tester.tap(headerButton('Bookmark'));
        await pumpUntilWorker(tester, () => gate.putEntered!.isCompleted);
        expect(f.reader.bookmarkPending, true);
        expect(
          tester
              .widget<BusyBooksHeaderIconButton>(headerButton('Bookmark'))
              .onPressed,
          isNull,
        );
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        final menus = <List<Map>>[];
        await mainMenuSelect(
          tester,
          'Bookmark',
          snapshots: menus,
          tooltip: 'Book Actions',
        );
        expect(
          menus.single.singleWhere((e) => e['label'] == 'Bookmark')['enabled'],
          false,
        );
        f.container.read(appRouterProvider).go('/notebook/$otherId');
        await tester.pump();
        gate.putProceed!.complete();
        await runWorkerAction(tester, () async {
          await f.container.read(workspaceControllerProvider.notifier).flush();
          expect((await f.store.execute(LoadAnnotations(bookId))).length, 1);
          expect(await f.store.execute(LoadAnnotations(otherId)), isEmpty);
        }, settle: false);
        await pumpUntilWorker(
          tester,
          () => f.state.bookId == otherId,
          settle: false,
        );
        await tester.pump();
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          '/read/$otherId',
        );
        expect(find.byType(ReadingContent), findsOneWidget);
        expect(gate.calls.where((x) => x == InsertAnnotation).length, 1);
      } finally {
        if (!gate.putProceed!.isCompleted) gate.putProceed!.complete();
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  testWidgets(
    'right header menu host failure recovers and stale native selections cannot act on a replacement view',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.checkedEvent('location', {
          'anchor': {'page': 0},
        });
      });
      final delayed = Completer<int?>();
      List<Map>? opened;
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        const channel = MethodChannel(nativeMenuChannelName);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (c) async {
              if (c.method == 'show') {
                throw PlatformException(
                  code: 'fixture-menu',
                  message: 'Menu host failed',
                );
              }
              return null;
            });
        await tester.tap(find.byTooltip('Main Menu'));
        await tester.pump();
        expect(find.byType(MenuItemButton), findsNothing);
        expect(find.byType(PopupMenuItem<String>), findsNothing);
        expect(
          find.text('The menu could not be opened. Please try again.'),
          findsOneWidget,
        );
        expect(f.state.error, isNull);
        await mainMenuSelect(tester, null);
        expect(tester.takeException(), isNull);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (c) async {
              if (c.method == 'show') {
                opened = nativeLeaves((c.arguments as Map)['entries'] as List);
                return delayed.future;
              }
              return true;
            });
        await tester.tap(find.byTooltip('Book Actions'));
        await pumpUntilWorker(tester, () => opened != null);
        f.container.read(appRouterProvider).go('/notebook/${f.state.bookId}');
        await tester.pumpAndSettle();
        delayed.complete(opened!.indexWhere((e) => e['label'] == 'Bookmark'));
        await tester.pumpAndSettle();
        await runWorkerAction(
          tester,
          () => f.container.read(workspaceControllerProvider.notifier).flush(),
        );
        expect(f.reader.annotations, isEmpty);
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          startsWith('/read/'),
        );
      } finally {
        if (!delayed.isCompleted) delayed.complete();
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  for (final fixture in [
    'reflowable.epub',
    'fixed-layout.epub',
    'text.pdf',
    'image-only.pdf',
  ]) {
    testWidgets(
      'right header native Appearance first use, host recovery and live resize preserve the $fixture passage',
      (tester) async {
        late ReaderFixture f;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            fixture,
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          );
          await f.checkedEvent('metadata', {
            'fixed': fixture != 'reflowable.epub',
          });
        });
        final location = Map.of(f.state.location);
        var fail = true;
        final requests = <Map>[];
        try {
          await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel(nativeMenuChannelName),
                (call) async {
                  if (call.method != 'show') return null;
                  requests.add(call.arguments as Map);
                  if (fail) {
                    throw PlatformException(
                      code: 'fixture-menu',
                      message: 'Fixture host failure',
                    );
                  }
                  return null;
                },
              );
          final label = fixture == 'reflowable.epub'
              ? 'Appearance'
              : 'View Options';
          final trigger = tester.getRect(headerButton(label));
          f.calls.clear();
          await tester.tap(headerButton(label));
          await pumpUntilWorker(tester, () => requests.isNotEmpty);
          expect(find.byType(MenuAnchor), findsNothing);
          expect(
            find.text('The menu could not be opened. Please try again.'),
            findsOneWidget,
          );
          expect(f.state.error, isNull);
          expect(f.state.ready, true);
          expect(f.state.error, isNull);
          expect(f.state.location, location);
          expect(
            (requests.single['anchor'] as Map)['x'],
            closeTo(trigger.left, .01),
          );
          expect(
            (requests.single['anchor'] as Map)['y'],
            closeTo(trigger.top, .01),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          fail = false;
          tester.view.physicalSize = const Size(1100, 850);
          await tester.pumpAndSettle();
          final relocated = tester.getRect(headerButton(label));
          await tester.tap(headerButton(label));
          await pumpUntilWorker(tester, () => requests.length == 2);
          expect(
            (requests.last['anchor'] as Map)['x'],
            closeTo(relocated.left, .01),
          );
          expect(
            (requests.last['anchor'] as Map)['y'],
            closeTo(relocated.top, .01),
          );
          final entries = nativeLeaves(requests.last['entries'] as List);
          expect(
            entries.any((row) => row['label'] == 'Font size'),
            fixture == 'reflowable.epub',
          );
          expect(
            entries.any((row) => row['label'] == 'Rotation'),
            fixture.endsWith('.pdf'),
          );
          await runWorkerAction(tester, () async {
            await appCommands(tester).execute(BusyBooksCommandIds.appearance);
          });
          expect(requests, hasLength(3));
          expect(f.calls.where((call) => call.method == 'popover'), isEmpty);
          expect(f.state.location, location);
          expect(f.state.error, isNull);
        } finally {
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }

  testWidgets(
    'right header full application consumes and replaces the native icon catalog',
    (tester) async {
      var pixels = image.encodePng(
        image.Image(width: 2, height: 2)..setPixelRgb(0, 0, 255, 0, 0),
      );
      var revision = 1;
      final icons = GtkHeaderIconService.testing(
        loadBatch: (_) async => {
          'home.ltr': {
            'bytes': pixels,
            'resolvedName': 'go-home-symbolic',
            'scale': 1,
            'pixelWidth': 2,
            'pixelHeight': 2,
          },
          'mainMenu.ltr': {
            'bytes': pixels,
            'resolvedName': 'open-menu-symbolic-$revision',
            'scale': 1,
            'pixelWidth': 2,
            'pixelHeight': 2,
          },
        },
      );
      await icons.initialize();
      final window = WindowControlService(nativeWindow: HeaderWindow());
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          headerIcons: icons,
          windowControls: window,
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final main = find.byType(BusyBooksMainMenuButton);
        expect(main, findsOneWidget);
        final native = find.descendant(of: main, matching: find.byType(Image));
        expect(native, findsOneWidget);
        final before = tester.widget<Image>(native).image;
        final homeIcon = find.descendant(
          of: headerButton('Home'),
          matching: find.byType(Image),
        );
        expect(homeIcon, findsOneWidget);
        final homeBefore = tester.widget<Image>(homeIcon).image;
        revision = 2;
        pixels = image.encodePng(
          image.Image(width: 2, height: 2)..setPixelRgb(0, 0, 0, 0, 255),
        );
        await icons.initialize();
        await tester.pumpAndSettle();
        expect(
          GtkHeaderIconScope.of(tester.element(main))
              .catalog
              .assets['mainMenu.ltr']!
              .resolvedName,
          'open-menu-symbolic-2',
        );
        expect(tester.widget<Image>(native).image, isNot(same(before)));
        expect(tester.widget<Image>(homeIcon).image, isNot(same(homeBefore)));
        expect(
          (tester.widget<Image>(native).image as MemoryImage).bytes,
          orderedEquals(pixels),
        );
        expect((before as MemoryImage).bytes, isNot(orderedEquals(pixels)));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
        debugDefaultTargetPlatformOverride = null;
        icons.dispose();
      }
    },
  );
  testWidgets(
    'right header real bookmark activation cannot enqueue duplicate insertion at a blocked write',
    (tester) async {
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      final window = WindowControlService(nativeWindow: HeaderWindow());
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: window,
          wrapStore: (s) => gate = AnnotationStoreGate(s),
        );
        await f.checkedEvent('location', {
          'anchor': {'page': 0, 'y': .1},
          'reference': 'Page 1',
        });
      });
      gate.putEntered = Completer<void>();
      gate.putProceed = Completer<void>();
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is BusyBooksHeaderIconButton && w.tooltip == 'Bookmark',
          ),
        );
        await pumpUntilWorker(tester, () => gate.putEntered!.isCompleted);
        await tester.tap(
          find.byWidgetPredicate(
            (w) => w is BusyBooksHeaderIconButton && w.tooltip == 'Bookmark',
          ),
        );
        await tester.pump();
        expect(gate.calls.where((c) => c == InsertAnnotation).length, 1);
        gate.putProceed!.complete();
        await pumpUntilWorker(tester, () => f.reader.bookmarked);
        late List persisted;
        await runWorkerAction(tester, () async {
          await f.container.read(workspaceControllerProvider.notifier).flush();
          persisted = await f.store.execute(LoadAnnotations(f.state.bookId!));
        });
        expect(persisted.length, 1);
      } finally {
        if (!gate.putProceed!.isCompleted) gate.putProceed!.complete();
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'home header places compact location between page controls independently of history',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create('text.pdf');
        await f.event('metadata', {
          'pages': 322,
          'labels': List.generate(322, (i) => '${i - 25}'),
          'fixed': true,
        });
        await f.event('navigation', {
          'previous': true,
          'next': true,
          'back': true,
        });
        await f.event('location', {
          'anchor': {'page': 280},
          'progress': .87,
        });
      });
      try {
        await tester.pumpWidget(sidebarApplication(f));
        await tester.pumpAndSettle();
        final previous = find.byKey(const ValueKey('reader-previous'));
        final next = find.byKey(const ValueKey('reader-next'));
        final location = find.byKey(const ValueKey('reader-location'));
        expect(previous, findsOneWidget);
        expect(next, findsOneWidget);
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(previous).nativeIcon,
          BusyBooksLinuxHeaderIcon.previous,
        );
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(next).nativeIcon,
          BusyBooksLinuxHeaderIcon.next,
        );
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(previous).icon,
          BusyBooksGlyphs.headerBackFor(TextDirection.ltr),
        );
        expect(BusyBooksLinuxHeaderIcon.previous.gtkNames, [
          'go-previous-symbolic',
        ]);
        expect(BusyBooksLinuxHeaderIcon.next.gtkNames, ['go-next-symbolic']);
        expect(BusyBooksLinuxHeaderIcon.previous.directionSensitive, isTrue);
        expect(BusyBooksLinuxHeaderIcon.next.directionSensitive, isTrue);
        expect(
          tester.getSize(previous),
          Size.square(BusyBooksSizes.iconButton),
        );
        expect(find.text('255'), findsOneWidget);
        expect(find.text('Page 255'), findsNothing);
        final home = find.byKey(const ValueKey('book-home'));
        expect(home, findsOneWidget);
        expect(
          tester.getRect(home).right,
          lessThan(tester.getRect(previous).left),
        );
        expect(f.reader.viewport.bottom, closeTo(850, 1));
        await tester.tap(next);
        await tester.pumpAndSettle();
        expect(f.dispatches.last['action'], 'next');
        await runWorkerAction(
          tester,
          () => f.event('navigation', {'previous': false, 'next': false}),
        );
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(previous).onPressed,
          isNull,
        );
        expect(
          tester.widget<BusyBooksLinuxHeaderIconButton>(next).onPressed,
          isNull,
        );

        expect(
          tester.getRect(location).left - tester.getRect(previous).right,
          BusyBooksSpacing.headerInset,
        );
        expect(
          tester.getRect(next).left - tester.getRect(location).right,
          BusyBooksSpacing.headerInset,
        );
        expect(tester.getRect(previous).top, tester.getRect(next).top);
        expect(tester.getRect(previous).top, lessThan(70));
        expect(tester.getRect(location).width, lessThanOrEqualTo(132));
        expect(find.text('281 / 322'), findsNothing);
        expect(
          find.bySemanticsLabel(
            RegExp(RegExp.escape('Page 255 · Physical page 281 / 322')),
          ),
          findsOneWidget,
        );
        expect(find.byTooltip('Go to Location'), findsNothing);
        tester.view.physicalSize = const Size(640, 850);
        await tester.pumpAndSettle();
        expect(previous, findsOneWidget);
        expect(next, findsOneWidget);
        expect(find.byKey(const ValueKey('book-home')), findsOneWidget);
        if (location.evaluate().isNotEmpty) {
          expect(
            tester.getRect(location).left - tester.getRect(previous).right,
            BusyBooksSpacing.headerInset,
          );
          expect(
            tester.getRect(next).left - tester.getRect(location).right,
            BusyBooksSpacing.headerInset,
          );
        } else {
          expect(
            tester.getRect(next).left - tester.getRect(previous).right,
            BusyBooksSpacing.headerInset,
          );
        }
        tester.view.physicalSize = const Size(480, 850);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('book-home')), findsOneWidget);
        final preceding = location.evaluate().isEmpty ? previous : location;
        expect(
          tester.getRect(next).left - tester.getRect(preceding).right,
          BusyBooksSpacing.headerInset,
        );
        f.searchController.open(category: BookSearchCategory.bookText);
        await tester.pumpAndSettle();
        expect(previous, findsNothing);
        expect(next, findsNothing);
        expect(
          find.byKey(const ValueKey('book-header-search')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await runWorkerAction(tester, f.dispose);
      }
    },
  );

  testWidgets(
    'ready PDF header fits long German page labels beside native window controls',
    (tester) async {
      late ReaderFixture f;
      const pageLabel = 'Anlagenverzeichnis und Quellenangaben · Seite 212';
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.container.read(appSettingsControllerProvider.notifier).update({
          'locale': 'de',
          'theme': 'dark',
        });
        await f.checkedEvent('metadata', {
          'pages': 2,
          'labels': [pageLabel, '2'],
          'fixed': true,
        });
        await f.checkedEvent('navigation', {'previous': true, 'next': true});
        await f.checkedEvent('location', {
          'anchor': {'page': 0},
        });
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        tester.platformDispatcher.textScaleFactorTestValue = 1.35;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        final header = find.byType(BookHeader);
        final controls = find.descendant(
          of: header,
          matching: find.byType(BusyBooksLinuxHeaderControlGroup),
        );
        final metrics = LinuxWindowMetricsScope.of(tester.element(header));
        expect(
          metrics.leftControlInset + metrics.rightControlInset,
          greaterThan(0),
        );
        final l = AppLocalizations.of(tester.element(header));
        final region = find.byKey(const ValueKey('reader-add-region'));
        expect(region, findsOneWidget);
        expect(find.text(pageLabel), findsOneWidget);
        final bounds = tester.getRect(header);
        void groupsFit() {
          final leading = tester.getRect(controls.first);
          final trailing = tester.getRect(controls.last);
          final size = tester.getRect(header);
          expect(
            leading.right + 2 * BusyBooksSpacing.headerInset,
            lessThan(trailing.left),
          );
          expect(
            leading.left,
            greaterThanOrEqualTo(size.left + metrics.leftControlInset),
          );
          expect(
            trailing.right,
            lessThanOrEqualTo(size.right - metrics.rightControlInset),
          );
          expect(tester.takeException(), isNull);
        }

        expect(bounds.width, greaterThan(1000));
        groupsFit();
        tester.view.physicalSize = const Size(600, 850);
        await tester.pumpAndSettle();
        groupsFit();
        expect(region, findsNothing);
        expect(find.text(pageLabel), findsNothing);
        tester.view.physicalSize = const Size(410, 850);
        await tester.pumpAndSettle();
        groupsFit();
        final actions = find.byTooltip(l.bookActions);
        expect(
          find.descendant(
            of: actions,
            matching: find.byIcon(BusyBooksGlyphs.bookActions),
          ),
          findsOneWidget,
        );
        final items = await chooseNativeMenu(tester, actions, null);
        expect(
          items.map((item) => item['label']),
          containsAll([
            l.addRegion,
            l.previousPage,
            l.nextPage,
            l.viewOptions,
            l.bookmark,
          ]),
        );
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
}
