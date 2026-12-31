import 'dart:async';
import 'dart:io';

import 'package:busybooks/main.dart' as application;
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/busybooks_app.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/desktop_frame.dart';
import 'package:busybooks/src/app/linux/linux_window_host.dart';
import 'package:busybooks/src/app/startup_failure.dart';
import 'package:busybooks/src/app/system_accent.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/core/atomic_file_writer.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/platform/app_platform.dart';
import 'package:busybooks/src/platform/speech_service.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/presentation/welcome_screen.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../support/forwarding_store.dart';
import '../support/widget_worker.dart';

class _HoldDeletedSnapshot extends ForwardingStore {
  _HoldDeletedSnapshot(super.inner);

  final release = Completer<void>();
  bool deleted = false;
  bool refreshing = false;

  @override
  Future<T> execute<T>(StoreRequest<T> request) async {
    if (deleted && request is LoadSnapshot) {
      refreshing = true;
      await release.future;
    }
    final result = await super.execute(request);
    if (request is DeleteCollection) deleted = true;
    return result;
  }
}

void main() {
  test(
    'settings replace, reject a failed publication and recover damage',
    () async {
      final root = await Directory.systemTemp.createTemp('busybooks-settings-');
      addTearDown(() => root.delete(recursive: true));
      final path = p.join(root.path, 'settings.json');
      final store = JsonFileLocalSettingsStore(path);
      expect(await store.load(), isEmpty);
      await store.save({'theme': 'light'});
      await store.save({'theme': 'dark'});
      final file = File(path);
      final before = await file.readAsBytes();
      await expectLater(
        const AtomicFileWriter().writeBytes(
          path,
          [0],
          overwrite: true,
          beforePublish: () =>
              throw const FileSystemException('injected failure'),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await file.readAsBytes(), before);
      expect((await JsonFileLocalSettingsStore(path).load())['theme'], 'dark');
      expect(await root.list().length, 1);
      await file.writeAsString('{broken');
      final recovery = await StartupAppSettings.load(store);
      expect(recovery.error, isA<FormatException>());
      await store.save({'theme': 'light'});
      final backup = await root.list().singleWhere(
        (e) => e.path.contains('.damaged-'),
      );
      expect(await File(backup.path).readAsString(), '{broken');
      expect((await JsonFileLocalSettingsStore(path).load())['theme'], 'light');
      if (Platform.isMacOS) {
        final current = await file.readAsBytes();
        await expectLater(
          const AtomicFileWriter().writeBytes(path, [0], overwrite: false),
          throwsA(isA<AtomicFileAlreadyExistsException>()),
        );
        expect(await file.readAsBytes(), current);
        await const AtomicFileWriter().writeBytes(
          path,
          [1],
          overwrite: true,
          acceptReplaced: (old) async {
            expect(await File(old).readAsBytes(), current);
            return true;
          },
        );
        expect(await file.readAsBytes(), [1]);
      }
      if (Platform.isIOS) {
        await expectLater(
          const AtomicFileWriter().writeBytes(path, [0], overwrite: false),
          throwsUnsupportedError,
        );
        await expectLater(
          const AtomicFileWriter().writeBytes(
            path,
            [0],
            overwrite: true,
            acceptReplaced: (_) => true,
          ),
          throwsUnsupportedError,
        );
      }
    },
  );

  test(
    'failed initialization releases the lock, collections survive reopen',
    () async {
      final root = await Directory.systemTemp.createTemp('busybooks-profile-');
      addTearDown(() => root.delete(recursive: true));
      final dbPath = p.join(root.path, 'reading-data.sqlite');
      final future = sqlite3.open(dbPath);
      future.execute('PRAGMA user_version=999');
      future.close();
      await expectLater(ReadingDataStore.open(root.path), throwsStateError);
      final repair = sqlite3.open(dbPath);
      expect(repair.userVersion, 999);
      repair.userVersion = 0;
      repair.close();
      final store = await ReadingDataStore.open(root.path);
      late String id;
      try {
        expect(
          await File(p.join(root.path, '.reading-data-lock')).exists(),
          isTrue,
        );
        id = (await store.execute(const CreateCollection('Alpine'))).id;
        await store.execute(RenameCollection(id, 'Peaks'));
      } finally {
        await store.close();
      }
      final reopened = await ReadingDataStore.open(root.path);
      try {
        final collection = await reopened.execute(OpenCollection(id));
        expect(collection.name, 'Peaks');
        expect(collection.books, isEmpty);
        expect(
          (await reopened.execute(const LoadSnapshot()))
              .recent
              .single
              .resourceId,
          id,
        );
      } finally {
        await reopened.close();
      }
    },
  );

  final iPad = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets(
    'deleting a collection returns Home before the Recent refresh completes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1180, 820);
      addTearDown(tester.view.reset);
      late Directory root;
      late _HoldDeletedSnapshot store;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('busybooks-delete-');
        store = _HoldDeletedSnapshot(await ReadingDataStore.open(root.path));
      });
      final scope = ProviderContainer(
        overrides: [
          busyBooksRouting,
          readingDataStoreProvider.overrideWithValue(store),
          startupAppSettingsProvider.overrideWithValue(
            StartupAppSettings(
              AppSettings(),
              JsonFileLocalSettingsStore(p.join(root.path, 'settings.json')),
            ),
          ),
        ],
      );
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: const BusyBooksApp(),
          ),
        );
        final controller = scope.read(workspaceControllerProvider.notifier);
        await runWorkerAction(
          tester,
          () => controller.createCollection('Trial'),
        );
        final router = scope.read(appRouterProvider);
        router.go('/workspace');
        await tester.pumpAndSettle();
        if (find.text('Delete Collection').evaluate().isEmpty) {
          await tester.tap(
            find.byKey(const ValueKey('collection-sidebar-toggle')),
          );
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Delete Collection'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await pumpUntilWorker(tester, () => store.refreshing);
        expect(scope.read(workspaceControllerProvider).workspace, isNull);
        expect(find.byType(WelcomeScreen), findsOneWidget);
        router.go('/settings');
        await tester.pumpAndSettle();
        store.release.complete();
        await runWorkerAction(tester, controller.refresh);
        expect(scope.read(workspaceControllerProvider).collections, isEmpty);
        expect(router.routeInformationProvider.value.uri.path, '/settings');
      } finally {
        if (!store.release.isCompleted) store.release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
        await tester.runAsync(() async {
          await store.close();
          await root.delete(recursive: true);
        });
      }
    },
    variant: iPad,
  );
  testWidgets(
    'startup never initializes desktop windows and retry is single-flight',
    (tester) async {
      expect(isIPad, isTrue);
      expect(hasDesktopHost, isFalse);
      await application.initializeWindow();
      final gate = Completer<void>();
      var attempts = 0;
      await tester.pumpWidget(
        BusyBooksStartupFailure(
          error: const FileSystemException('unavailable'),
          retry: () async {
            attempts++;
            await gate.future;
          },
        ),
      );
      expect(find.byType(WindowsWindowHost), findsNothing);
      expect(find.byType(LinuxWindowHost), findsNothing);
      expect(find.text('Close'), findsNothing);
      expect(find.textContaining('BUSYBOOKS_PROFILE'), findsNothing);
      await tester.tap(find.text('Retry'));
      await tester.tap(find.text('Retry'));
      expect(attempts, 1);
      gate.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      expect(attempts, 2);
      await tester.pumpAndSettle();
    },
    variant: iPad,
  );

  testWidgets(
    'iPad workspace is touch accessible without desktop or reader services',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(820, 1180);
      addTearDown(tester.view.reset);
      late Directory root;
      late ReadingDataStore store;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('busybooks-ui-');
        store = await ReadingDataStore.open(root.path);
      });
      final settings = JsonFileLocalSettingsStore(
        p.join(root.path, 'settings.json'),
      );
      final scope = ProviderContainer(
        overrides: [
          busyBooksRouting,
          readingDataStoreProvider.overrideWithValue(store),
          startupAppSettingsProvider.overrideWithValue(
            StartupAppSettings(AppSettings(), settings),
          ),
        ],
      );
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: const BusyBooksApp(),
          ),
        );
        await tester.pumpAndSettle();
        final home = find.byType(WelcomeScreen);
        expect(home, findsOneWidget);
        tester.view.physicalSize = const Size(1180, 820);
        tester.platformDispatcher.textScaleFactorTestValue = 3.2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        final titles = find.text('BusyBooks');
        expect(titles, findsNWidgets(2));
        for (final title in tester.renderObjectList<RenderParagraph>(titles)) {
          expect(
            title.size.height,
            greaterThanOrEqualTo(title.getMaxIntrinsicHeight(title.size.width)),
            reason: 'Both iPad headers must fit the complete scaled line.',
          );
        }
        final actionText = find.descendant(
          of: find.byKey(const ValueKey('welcome-open-book')),
          matching: find.byType(RichText),
        );
        final labels = tester.renderObjectList<RenderParagraph>(actionText);
        expect(labels.length, greaterThanOrEqualTo(2));
        for (final label in labels) {
          expect(
            label.didExceedMaxLines,
            isFalse,
            reason: label.text.toPlainText(),
          );
        }
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.view.physicalSize = const Size(820, 1180);
        await tester.pumpAndSettle();
        expect(
          find.text('Recently opened books and collections will appear here.'),
          findsOneWidget,
        );
        final registry = BusyBooksCommandRegistryScope.read(
          tester.element(home),
        )!;
        for (final id in [
          BusyBooksCommandIds.export,
          BusyBooksCommandIds.addBooks,
          BusyBooksCommandIds.fullScreen,
          BusyBooksCommandIds.moveBook,
          BusyBooksCommandIds.readAloud,
        ]) {
          expect(await registry.execute(id), isFalse);
        }
        expect(find.byType(WindowsWindowHost), findsNothing);
        expect(find.byKey(const ValueKey('welcome-open-book')), findsOneWidget);
        expect(registry[BusyBooksCommandIds.open]?.canExecute, isTrue);
        final region = registry[BusyBooksCommandIds.addRegion]!;
        expect(region.canExecute, isFalse);
        final binding = region.shortcut!.activator as SingleActivator;
        expect(binding.trigger, LogicalKeyboardKey.keyR);
        expect(binding.meta && binding.shift, isTrue);
        final router = scope.read(appRouterProvider);
        const files = MethodChannel('io.busystack.busybooks/documents');
        final messenger = tester.binding.defaultBinaryMessenger;
        final lateSelection = Completer<List<Object>>();
        var selections = 0;
        messenger.setMockMethodCallHandler(files, (call) async {
          expect(call.method, 'pick');
          expect(call.arguments, isFalse);
          return ++selections == 1 ? <Object>[] : lateSelection.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(files, null));
        for (var n = 0; n < 2; n++) {
          await tester.tap(find.byKey(const ValueKey('welcome-open-book')));
          await tester.pumpAndSettle();
          expect(home, findsOneWidget);
        }
        expect(selections, 2);
        router.go('/settings');
        await tester.pumpAndSettle();
        lateSelection.complete([
          {
            'path': '/Files/Delayed.pdf',
            'bookmark': Uint8List.fromList([7]),
          },
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Application appearance'), findsOneWidget);
        expect(scope.read(workspaceControllerProvider).recent, isEmpty);
        expect(scope.exists(readerControllerProvider), isFalse);
        router.go('/');
        await tester.pumpAndSettle();
        router.go('/read/test');
        await tester.pumpAndSettle();
        expect(home, findsOneWidget);
        for (final size in [
          const Size(1180, 820),
          const Size(375, 486),
          const Size(320, 560),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find
                .byKey(const ValueKey('welcome-create-collection'))
                .hitTestable(),
            findsOneWidget,
          );
        }
        tester.view.padding = const FakeViewPadding(top: 24);
        await tester.pumpAndSettle();
        expect(
          tester
              .getTopLeft(find.byKey(const ValueKey('welcome-sidebar-toggle')))
              .dy,
          greaterThanOrEqualTo(68),
        );
        await tester.tap(
          find.byKey(const ValueKey('welcome-create-collection')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(EditableText), 'Alpine');
        tester.view.viewInsets = const FakeViewPadding(bottom: 245);
        await tester.pumpAndSettle();
        expect(find.text('Save').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Save'));
        tester.view.resetViewInsets();
        await pumpUntilWorker(
          tester,
          () =>
              find.text('This collection has no books.').evaluate().isNotEmpty,
        );
        expect(find.text('Alpine'), findsWidgets);
        expect(find.text('Add Books'), findsWidgets);
        expect(scope.exists(readerControllerProvider), isFalse);
        await tester.tap(find.byKey(const ValueKey('collection-home')));
        await pumpUntilWorker(tester, () => home.evaluate().isNotEmpty);
        router.go('/settings?page=reading');
        await tester.pumpAndSettle();
        expect(find.text('Font family'), findsOneWidget);
        router.go('/');
        await tester.pumpAndSettle();
        router.go('/settings?page=data');
        await tester.pumpAndSettle();
        expect(find.text('Back Up Reading Data'), findsOneWidget);
        expect(find.text('Restore Backup'), findsOneWidget);
        for (var i = 0; i < 3; i++) {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
            await tester.pump();
          }
        }
        expect(scope.read(readingDataStoreProvider), same(store));
        expect(scope.exists(windowControlServiceProvider), isFalse);
        expect(scope.exists(systemAccentColorProvider), isFalse);
        expect(scope.exists(linuxAccentCoordinatorProvider), isFalse);
        expect(scope.exists(readerControllerProvider), isFalse);
        expect(scope.exists(speechServiceProvider), isFalse);

        // Enter through the real shortcut registry, with the same SQLite
        // workspace and a resizable window, after the lifecycle transitions.
        router.go('/');
        tester.view.physicalSize = const Size(1000, 760);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(scope.read(bookSearchSessionProvider).active, isTrue);
        expect(
          find.byKey(const ValueKey('book-header-search')),
          findsOneWidget,
        );
        tester.view.physicalSize = const Size(375, 486);
        tester.view.viewInsets = const FakeViewPadding(bottom: 190);
        await tester.pumpAndSettle();
        expect(scope.read(bookSearchSessionProvider).active, isTrue);
        scope.read(bookSearchSessionProvider.notifier).close();
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('book-header-search')), findsNothing);
        expect(scope.read(readingDataStoreProvider), same(store));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
        await tester.runAsync(() async {
          await store.close();
          await root.delete(recursive: true);
        });
      }
    },
    variant: iPad,
  );
}
