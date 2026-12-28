import 'dart:async';

import 'package:busybooks/src/app/app_metadata.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/command_focus.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/product_actions.dart' as product;
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/presentation/book_workspace_screen.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/presentation/reader_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaru/yaru.dart';

import '../support/annotation_store_gate.dart';
import '../support/reader_application.dart';
import '../support/reader_fixture.dart';
import '../support/widget_worker.dart';

void main() {
  for (final view in ['read', 'split']) {
    testWidgets(
      'production $view modals preserve router, book and protected draft',
      (tester) async {
        final launched = <String>[];
        const launcher = MethodChannel('plugins.flutter.io/url_launcher');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(launcher, (call) async {
          if (call.method == 'launch') {
            launched.add((call.arguments as Map)['url'] as String);
          }
          return true;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        late ReaderFixture f;
        late AnnotationStoreGate gate;
        late ReadingAnnotation annotation;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
            wrapStore: (store) => gate = AnnotationStoreGate(store),
          );
          await f.openSelectionNote();
          await f.reader.highlight(note: 'Saved note');
          annotation = f.reader.annotations.single;
          gate.fail = true;
          f.notes.edit(annotation, 'Protected unsaved note');
          try {
            await f.notes.save(annotation.id);
          } catch (_) {}
        });
        try {
          await mountHeaderApplication(tester, f, '/$view/${f.state.bookId}');
          final navigator = rootNavigatorKey.currentState;
          final router = f.container.read(appRouterProvider);
          final workspace = find.byType(BookWorkspaceScreen).evaluate().single;
          final readerScaffold = find.descendant(
            of: find.byType(BookWorkspaceScreen),
            matching: find.byType(Scaffold),
          );
          final nativeReaderBackground = find.descendant(
            of: find.byType(ReadingContent),
            matching: find.byWidgetPredicate(
              (widget) => switch (widget) {
                ColoredBox(
                  color: Colors.transparent,
                  child: SizedBox(
                    width: double.infinity,
                    height: double.infinity,
                  ),
                ) =>
                  true,
                _ => false,
              },
            ),
          );
          expect(
            tester.widget<Scaffold>(readerScaffold).backgroundColor,
            Colors.transparent,
          );
          expect(nativeReaderBackground, findsOneWidget);
          final session = f.reader.sessionId;
          final location = Map.of(f.state.location);
          final draft = f.drafts.drafts[annotation.id]!;
          for (final dismissal in ['escape', 'cancel', 'backdrop']) {
            unawaited(
              appCommands(tester).execute(BusyBooksCommandIds.bookProperties),
            );
            await pumpUntilWorker(
              tester,
              () => find.text('Book Properties').evaluate().isNotEmpty,
            );
            expect(tester.takeException(), isNull);
            expect(rootNavigatorKey.currentState, same(navigator));
            expect(f.state.modalFrame, isNotNull);
            expect(nativeReaderBackground, findsNothing);
            expect(
              find.byWidgetPredicate(
                (w) => w is RawImage && w.image == f.state.modalFrame,
              ),
              findsOneWidget,
            );
            expect(f.reader.interactive, isFalse);
            final previous = f.dispatches.length;
            await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
            expect(f.dispatches.length, previous);
            switch (dismissal) {
              case 'escape':
                await tester.sendKeyEvent(LogicalKeyboardKey.escape);
              case 'cancel':
                await tester.tap(
                  find.widgetWithText(BusyBooksDialogButton, 'Cancel'),
                );
              case 'backdrop':
                await tester.tapAt(const Offset(12, 200));
            }
            await pumpUntilWorker(
              tester,
              () => f.state.modalFrame == null && f.reader.interactive,
            );
            expect(find.text('Book Properties'), findsNothing);
            expect(nativeReaderBackground, findsOneWidget);
            expect(tester.takeException(), isNull);
            expect(f.container.read(appRouterProvider), same(router));
            expect(
              find.byType(BookWorkspaceScreen).evaluate().single,
              same(workspace),
            );
            expect(f.reader.sessionId, session);
            expect(f.state.location, location);
            expect(f.drafts.drafts[annotation.id]!.text, draft.text);
            expect(f.drafts.drafts[annotation.id]!.revision, draft.revision);
            await mainMenuSelect(tester, 'About BusyBooks');
            await pumpUntilWorker(
              tester,
              () => find.byType(BusyBooksDialogShell).evaluate().isNotEmpty,
            );
            expect(f.state.modalFrame, isNotNull);
            final about = find.byType(BusyBooksDialogShell);
            final shell = tester.widget<BusyBooksDialogShell>(about);
            expect(shell.maxWidth, 420);
            expect(shell.actions, isEmpty);
            expect(shell.header, isA<BusyBooksDialogTitleBar>());
            final identity = find.descendant(
              of: about,
              matching: find.byType(BusyBooksDialogIdentity),
            );
            expect(identity, findsOneWidget);
            expect(
              tester
                  .widget<Image>(
                    find.descendant(of: identity, matching: find.byType(Image)),
                  )
                  .image,
              const AssetImage('assets/branding/busybooks_logo.png'),
            );
            expect(
              tester.widget<BusyBooksDialogIdentity>(identity).title,
              'BusyBooks',
            );
            expect(
              find.descendant(
                of: identity,
                matching: find.byWidgetPredicate(
                  (w) => w is SizedBox && w.width == 128 && w.height == 128,
                ),
              ),
              findsOneWidget,
            );
            expect(find.text('Personal Library and Reader'), findsOneWidget);
            expect(find.text(busyBooksAppVersion), findsOneWidget);
            final versionTag = find.byKey(const ValueKey('about-version-tag'));
            expect(
              (tester.widget<DecoratedBox>(versionTag).decoration
                      as BoxDecoration)
                  .color,
              Theme.of(tester.element(versionTag)).colorScheme.primary,
            );
            final groups = tester
                .widgetList<BusyBooksGroupedList>(
                  find.descendant(
                    of: about,
                    matching: find.byType(BusyBooksGroupedList),
                  ),
                )
                .toList();
            expect(groups.map((group) => group.title), [
              'App information',
              'Source Code',
            ]);
            expect(groups.every((group) => group.filled), isTrue);
            final appInfoRows = groups.first.children
                .cast<BusyBooksActionRow>();
            expect(appInfoRows.map((row) => row.title), ['License', 'Website']);
            expect(find.text('Apache License 2.0'), findsOneWidget);
            final sourceRow = groups.last.children.single as BusyBooksActionRow;
            expect(sourceRow.title, 'busybooks · $busyBooksAppVersion');
            if (dismissal == 'escape') {
              for (final row in [...appInfoRows, sourceRow]) {
                await tester.tap(find.byWidget(row));
                await tester.pumpAndSettle();
              }
              expect(launched, [
                'https://www.apache.org/licenses/LICENSE-2.0',
                'https://busystack.org',
                'https://github.com/busystack/busybooks',
              ]);
              tester.platformDispatcher.textScaleFactorTestValue = 1.6;
              tester.view.physicalSize = const Size(540, 600);
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              await tester.drag(
                find.descendant(
                  of: about,
                  matching: find.byType(SingleChildScrollView),
                ),
                const Offset(0, -500),
              );
              await tester.pumpAndSettle();
              expect(find.text('Source Code').hitTestable(), findsOneWidget);
              expect(
                find
                    .descendant(
                      of: about,
                      matching: find.byType(BusyBooksDialogTitleBar),
                    )
                    .hitTestable(),
                findsOneWidget,
              );
              tester.platformDispatcher.clearTextScaleFactorTestValue();
              tester.view.physicalSize = const Size(1200, 850);
              await tester.pumpAndSettle();
            }
            switch (dismissal) {
              case 'escape':
                await tester.sendKeyEvent(LogicalKeyboardKey.escape);
              case 'cancel':
                await tester.tap(
                  find.descendant(
                    of: about,
                    matching: find.byWidgetPredicate(
                      (w) =>
                          w is YaruWindowControl &&
                          w.type == YaruWindowControlType.close,
                    ),
                  ),
                );
              case 'backdrop':
                await tester.tapAt(const Offset(12, 200));
            }
            await pumpUntilWorker(
              tester,
              () => f.state.modalFrame == null && f.reader.interactive,
            );
            expect(tester.takeException(), isNull);
            expect(f.reader.sessionId, session);
            expect(f.state.location, location);
          }
          // A nested error is another production shared-modal consumer. It must
          // keep the outer cover until both routes have actually unmounted.
          unawaited(
            appCommands(tester).execute(BusyBooksCommandIds.bookProperties),
          );
          await pumpUntilWorker(
            tester,
            () => find.text('Book Properties').evaluate().isNotEmpty,
          );
          final image = f.state.modalFrame;
          unawaited(
            product.showError(
              rootNavigatorKey.currentContext!,
              StateError('Modal recovery'),
            ),
          );
          await pumpUntilWorker(
            tester,
            () => find.text('Error').evaluate().isNotEmpty,
          );
          expect(f.state.modalFrame, same(image));
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Book Properties'), findsOneWidget);
          expect(f.state.modalFrame, same(image));
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await pumpUntilWorker(
            tester,
            () => f.state.modalFrame == null && f.reader.interactive,
          );
          expect(tester.takeException(), isNull);
          expect(f.reader.sessionId, session);
          expect(f.state.location, location);
          final openCalls = f.calls.where((c) => c.method == 'open').length;
          await runWorkerAction(tester, () => f.reader.send('next'));
          expect(f.dispatches.last['action'], 'next');
          expect(f.calls.where((c) => c.method == 'open').length, openCalls);
        } finally {
          gate.fail = false;
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }
  testWidgets(
    'production modal capture failure leaves the reader usable and reports recovery',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        final session = f.reader.sessionId, location = Map.of(f.state.location);
        f.onNativeCall = (call) async {
          if (call.method == 'capture') {
            throw PlatformException(
              code: 'reader-capture',
              message: 'Capture unavailable',
            );
          }
          return null;
        };
        await runWorkerAction(tester, () async {
          await appCommands(tester).execute(BusyBooksCommandIds.bookProperties);
        });
        expect(find.byType(BusyBooksDialogShell), findsNothing);
        expect(find.textContaining('Capture unavailable'), findsOneWidget);
        expect(f.state.modalFrame, isNull);
        expect(f.reader.interactive, isTrue);
        expect(f.reader.sessionId, session);
        expect(f.state.location, location);
        expect(tester.takeException(), isNull);
        f.onNativeCall = null;
        unawaited(
          appCommands(tester).execute(BusyBooksCommandIds.bookProperties),
        );
        await pumpUntilWorker(
          tester,
          () => find.byType(BusyBooksDialogShell).evaluate().isNotEmpty,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await pumpUntilWorker(
          tester,
          () => f.state.modalFrame == null && f.reader.interactive,
        );
        expect(tester.takeException(), isNull);
      } finally {
        f.onNativeCall = null;
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'native publication focus survives geometry and a legacy Split redirect',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        final id = f.state.bookId!;
        await mountHeaderApplication(tester, f, '/read/$id');
        await pumpUntilWorker(tester, () => f.reader.interactive);
        // Model a genuine native click after Flutter chrome owned focus. The
        // event mirrors that ownership without sending focus back to native.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        f.nativeFocused = true;
        await runWorkerAction(
          tester,
          () => f.event('contentFocus', {'source': 'pointer'}),
        );
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksPublicationFocusNode>(),
        );
        final session = f.reader.sessionId;
        final opens = f.calls.where((call) => call.method == 'open').length;
        f.acceptedDispatches.clear();
        tester.view.physicalSize = const Size(1400, 850);
        await pumpUntilWorker(
          tester,
          () =>
              f.reader.hasCurrentViewport &&
              f.acceptedDispatches.any(
                (command) => command['action'] == 'focus',
              ),
        );
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksPublicationFocusNode>(),
        );
        f.acceptedDispatches.clear();
        await runWorkerAction(tester, () async {
          f.container.read(appRouterProvider).go('/split/${f.state.bookId}');
        });
        await pumpUntilWorker(tester, () => f.reader.interactive);
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          '/read/$id',
        );
        expect(f.reader.sessionId, session);
        expect(f.calls.where((call) => call.method == 'open').length, opens);
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksPublicationFocusNode>(),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  testWidgets(
    'native publication focus loss does not reactivate Flutter chrome',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        final id = f.state.bookId!;
        await mountHeaderApplication(tester, f, '/read/$id');
        await pumpUntilWorker(tester, () => f.reader.interactive);
        FocusManager.instance.listenToApplicationLifecycleChangesIfSupported();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        f.nativeFocused = true;
        await runWorkerAction(
          tester,
          () => f.event('contentFocus', {'source': 'pointer'}),
        );
        expect(
          FocusManager.instance.primaryFocus,
          isA<BusyBooksPublicationFocusNode>(),
        );
        final chromeRequests = f.calls
            .where((call) => call.method == 'focusChrome')
            .length;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus,
          same(FocusManager.instance.rootScope),
        );
        expect(
          f.calls.where((call) => call.method == 'focusChrome').length,
          chromeRequests,
        );
        expect(tester.takeException(), isNull);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'native reader geometry follows sidebar animation frames and narrow overlays hide it',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'reflowable.epub',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        Map bounds() =>
            f.calls.lastWhere((c) => c.method == 'bounds').arguments as Map;
        final initial = bounds()['x'] as double;
        await runWorkerAction(
          tester,
          f.sidebarController.toggleOpen,
          settle: false,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        final middle = bounds()['x'] as double;
        await tester.pumpAndSettle();
        expect(middle, greaterThan(initial));
        expect(bounds()['x'], greaterThanOrEqualTo(middle));
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        expect(f.state.surfaceVisible, false);
        await runWorkerAction(tester, f.sidebarController.toggleOpen);
        expect(f.state.surfaceVisible, true);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
}
