import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/app_theme.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/product_actions.dart';
import 'package:busybooks/src/app/system_accent.dart';
import 'package:busybooks/src/book_workspace/presentation/book_workspace_screen.dart';
import 'package:busybooks/src/book_workspace/presentation/workspace_navigation.dart';
import 'package:busybooks/src/library/data/document_access.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/workspace/presentation/welcome_screen.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../support/historical_files_fixture.dart';

class _WelcomeState extends WorkspaceController {
  @override
  WorkspaceState build() => WorkspaceState(
    recent: [
      RecentResource({
        'path': '/fixtures/book.epub',
        'title': 'Standalone book',
        'resourceKind': 'book',
        'resourceId': 'a' * 64,
      }),
      RecentResource({
        'resourceId': 'collection:${'a' * 32}',
        'title': 'Independent collection',
        'resourceKind': 'collection',
      }),
    ],
  );
}

class _PendingRecent extends WorkspaceController {
  static const title = 'B, renamed in Properties';
  static final path = '/library/${'long directory/' * 8}B.pdf';
  final releaseRemoval = Completer<void>();
  final forgotten = <String>[];

  @override
  WorkspaceState build() => WorkspaceState(
    recent: [
      for (final id in ['A', 'B', 'C'])
        RecentResource({
          'resourceId': id,
          'resourceKind': 'book',
          'title': id,
          'path': id == 'B' ? path : '/library/$id.pdf',
        }),
    ],
    readingData: {
      'B': Book({'id': 'B', 'format': 'pdf', 'title': title, 'path': path}),
    },
  );

  @override
  Future<void> forgetRecent(RecentResource resource) async {
    forgotten.add(resource.resourceId);
    if (resource.resourceId == 'A') await releaseRemoval.future;
    state = state.copy(
      recent: state.recent
          .where((r) => r.resourceId != resource.resourceId)
          .toList(),
    );
  }
}

class _NavigationState extends WorkspaceController {
  final first = Completer<void>(), second = Completer<void>();
  @override
  WorkspaceState build() => const WorkspaceState.empty();
  @override
  Future<Workspace> preparePath(
    String path, {
    String? expectedId,
    DocumentGrant? document,
    bool acceptChanged = false,
  }) async {
    final a = path.endsWith('a.epub');
    await (a ? first : second).future;
    return Workspace({
      'id': (a ? 'a' : 'b').padRight(64, a ? 'a' : 'b'),
      'path': path,
      'kind': 'book',
      'name': a ? 'A' : 'B',
      'books': [
        {
          'path': path,
          'id': (a ? 'a' : 'b').padRight(64, a ? 'a' : 'b'),
          'title': a ? 'A' : 'B',
          'format': 'epub',
        },
      ],
    });
  }

  @override
  Future<bool> activateWorkspace(
    Workspace workspace, {
    Future<bool> Function()? validate,
    bool keepCollection = false,
    bool Function()? accept,
  }) async {
    if (validate != null && !await validate()) return false;
    if (accept != null && !accept()) return false;
    state = state.copy(
      workspace: workspace,
      openedBook: workspace.books.single,
    );
    return true;
  }

  @override
  Future<void> flush() async {}
}

class _NavigationReader extends ReaderController {
  @override
  ReaderState build() {
    ref.onDispose(() => unawaited(events.close()));
    return const ReaderState();
  }

  @override
  Future<void> open(String id) async {
    state = ReaderState(bookId: id, ready: true);
  }

  @override
  Future<void> close({AnnotationOpenRequest? incomingAnnotation}) async {
    state = const ReaderState();
  }

  @override
  Future<void> flush() async {}
  @override
  Future<void> show(bool value) async {}
}

class _SettingsStore implements LocalSettingsStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, dynamic> value) async {}
}

class _RecoveryState extends _WelcomeState {
  @override
  WorkspaceState build() => super.build().copy(
    error: FailureKind.database,
    moves: [
      const PendingMove(
        id: 'move-fixture',
        bookId: 'owner',
        source: '/fixtures/source.epub',
        destination: '/fixtures/destination.epub',
        stage: 'verified',
      ),
    ],
  );
}

void _expectHomeActions() {
  for (final key in [
    'welcome-open-book',
    'welcome-create-collection',
    'welcome-open-collection',
  ]) {
    expect(find.byKey(ValueKey(key)), findsOneWidget);
  }
}

// Existing desktop-test bridge: pump callbacks on the widget clock while the
// primary controller awaits its real serialized storage worker.
Future<void> _workspaceAction(
  WidgetTester tester,
  Future<void> Function() action,
) async {
  var done = false;
  Object? failure;
  StackTrace? trace;
  await tester.runAsync(() async {
    action().then<void>(
      (_) => done = true,
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        done = true;
      },
    );
  });
  final deadline = Stopwatch()..start();
  while (!done) {
    if (deadline.elapsed > const Duration(seconds: 30)) {
      fail('Workspace operation did not complete');
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}

Future<void> _profileHome(WidgetTester tester, bool historical) async {
  tester.view.physicalSize = const Size(1100, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late Directory owned;
  late HistoricalFilesFixture preserved;
  late ReadingDataStore store;
  late ProviderContainer container;
  late String id, collectionId;
  const note = 'Existing private note';
  const anchor = {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0};
  ProviderContainer providers() => ProviderContainer(
    overrides: [
      busyBooksRouting,
      readingDataStoreProvider.overrideWithValue(store),
      startupAppSettingsProvider.overrideWithValue(
        StartupAppSettings(AppSettings(), _SettingsStore()),
      ),
    ],
  );
  WorkspaceController controller() =>
      container.read(workspaceControllerProvider.notifier);
  Future<void> home() async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const WelcomeScreen(),
        ),
      ),
    );
    await _workspaceAction(tester, () => controller().refresh());
    await tester.pumpAndSettle();
    _expectHomeActions();
    expect(find.byType(BusyBooksStatusBox), findsNothing);
  }

  await _workspaceAction(tester, () async {
    owned = await Directory.systemTemp.createTemp('busybooks-profile-home-');
    final profile = p.join(owned.path, 'profile');
    preserved = await HistoricalFilesFixture.create(
      profile,
      present: historical,
    );
    store = await ReadingDataStore.open(profile);
    container = providers();
  });
  try {
    await home();
    expect(
      find.text('Recently opened books and collections will appear here.'),
      findsOneWidget,
    );
    await _workspaceAction(tester, () async {
      final snapshot = await store.execute(const LoadSnapshot());
      expectSync(snapshot.collections, isEmpty);
      expectSync(snapshot.moves, isEmpty);
      expectSync(snapshot.recent, isEmpty);
      final original = await File('test/fixtures/reflowable.epub')
          .copy(p.join(owned.path, 'original.epub'));
      id = (await controller().openPath(original.path)).books.single.id;
      await controller().savePosition(
        id,
        ReadingPosition(anchor: anchor, progress: .37),
      );
      await controller().saveAnnotation(
        ReadingAnnotation({
          'id': 'annotation-profile-home',
          'bookId': id,
          'annotationKind': 'bookmark',
          'anchor': anchor,
          'text': '',
          'note': note,
          'reference': 'Chapter 1',
          'color': 'yellow',
          'created': 1,
        }),
      );
      await controller().createCollection('Profile collection');
      collectionId = container.read(workspaceControllerProvider).workspace!.id;
      await controller().addBooks([original.path]);
      preserved.expectUnaccessed();
    });
    await home();
    final title = container
        .read(workspaceControllerProvider)
        .bookById(id)!
        .title;
    expect(find.text(title), findsOneWidget);
    expect(find.text('Profile collection'), findsOneWidget);

    // Recreate the complete primary session over the populated current DB.
    await tester.pumpWidget(const SizedBox.shrink());
    await _workspaceAction(tester, () async {
      container.dispose();
      await store.close();
      store = await ReadingDataStore.open(p.join(owned.path, 'profile'));
      container = providers();
      await controller().openCollection(collectionId);
      await controller().loadBook(id);
      final state = container.read(workspaceControllerProvider);
      expectSync(state.books.single.id, id);
      expectSync(state.bookById(id)!.anchor, anchor);
      expectSync(state.bookById(id)!.progress, .37);
      expectSync(state.annotations.single.note, note);
      expectSync(state.recent.map((r) => r.kind).toSet(), {
        'book',
        'collection',
      });
      preserved.expectUnaccessed();
      await File(p.join(owned.path, 'original.epub')).delete();
      final missing = await controller().loadBook(id);
      expectSync(missing.available, isFalse);
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(readerChannel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(readerChannel, null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: BookWorkspaceScreen(showAnnotations: true, id: id),
        ),
      ),
    );
    await _workspaceAction(tester, () async {
      await controller().flush();
      final unavailable = Completer<void>();
      final reader = container.listen(
        readerControllerProvider.select((state) => state.error),
        (_, error) {
          if (error != null && !unavailable.isCompleted) unavailable.complete();
        },
        fireImmediately: true,
      );
      try {
        await unavailable.future.timeout(const Duration(seconds: 20));
      } finally {
        reader.close();
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('original book is unavailable'), findsOneWidget);
    expect(find.text(note), findsNothing);
    await home();
    await _workspaceAction(tester, () async {
      final backup = p.join(owned.path, 'reading-data.busybooks');
      await store.execute(CreateBackup(backup, preferences: {}));
      await store.execute(RestoreBackup(backup));
      await controller().afterRestore();
      await controller().loadBook(id);
      final state = container.read(workspaceControllerProvider);
      expectSync(state.collections.single.id, collectionId);
      expectSync(state.annotations.single.note, note);
      expectSync(state.bookById(id)!.anchor, anchor);
      expectSync(state.recent.length, 2);
      preserved.expectUnaccessed();
    });
    await home();
    expect(find.text(title), findsOneWidget);
    expect(find.text('Profile collection'), findsOneWidget);
    // No intervening refresh or reopen should be needed to fix the Home row.
    await _workspaceAction(tester, () async {
      await controller().updateBook(
        id,
        const BookProperties(
          title: 'Updated on Home',
          author: '',
          series: '',
          seriesOrder: 0,
          cover: null,
          coverEdited: false,
        ),
      );
      await controller().closeWorkspace();
    });
    await tester.pumpAndSettle();
    expect(find.text('Updated on Home'), findsOneWidget);
    expect(find.text(title), findsNothing);
    await _workspaceAction(tester, () async {
      Object? failure;
      try {
        await controller().preparePath(p.join(owned.path, 'unavailable.epub'));
      } catch (error) {
        failure = error;
      }
      expectSync(failure, isNotNull);
      await controller().flush();
    });
    await tester.pumpAndSettle();
    final error = container.read(workspaceControllerProvider).error;
    expect(error, FailureKind.missing);
    expect(find.byType(BusyBooksStatusBox), findsOneWidget);
    expect(
      find.textContaining('Book not found at its saved location'),
      findsOneWidget,
    );
    _expectHomeActions();
    expect(tester.takeException(), isNull);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await _workspaceAction(tester, () async {
      container.dispose();
      await store.close();
      try {
        await preserved.verifyUnchanged();
      } finally {
        preserved.close();
        await owned.delete(recursive: true);
      }
    });
  }
}

void main() {
  for (final input in ['right click', 'keyboard', 'overflow']) {
    testWidgets(
      'Recent menu from $input keeps its resource across a delayed removal',
      (tester) async {
        tester.view.physicalSize = const Size(1150, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final model = _PendingRecent();
        final answer = Completer<int>();
        const channel = MethodChannel(nativeMenuChannelName);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var menus = 0;
        final entries = <List<Map>>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'show') return null;
          final rows = ((call.arguments as Map)['entries'] as List).cast<Map>();
          entries.add(rows);
          final remove = rows.indexWhere(
            (row) => row['label'] == 'Remove from Recent',
          );
          expect(remove, greaterThanOrEqualTo(0));
          return menus++ == 0 ? remove : answer.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              busyBooksRouting,
              workspaceControllerProvider.overrideWith(() => model),
              startupAppSettingsProvider.overrideWithValue(
                StartupAppSettings(AppSettings(), _SettingsStore()),
              ),
            ],
            child: MaterialApp(
              theme: buildBusyBooksTheme(
                brightness: Brightness.light,
                accentColor: busyBooksDefaultAccentColor,
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const WelcomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final second = find.byKey(const ValueKey(('book', 'B')));
        expect(find.text(_PendingRecent.title), findsOneWidget);
        expect(
          find.bySemanticsLabel(
            '${_PendingRecent.title} · Book · ${_PendingRecent.path}',
          ),
          findsOneWidget,
        );
        expect(
          find.byTooltip('More Actions · ${_PendingRecent.title}'),
          findsOneWidget,
        );
        final surface = find
            .descendant(of: second, matching: find.byType(Material))
            .first;
        expect(tester.getRect(surface).left, BusyBooksInsets.sidebarList.left);
        expect(
          tester.getRect(surface).right,
          BusyBooksSizes.sidebarWidth - BusyBooksInsets.sidebarList.right,
        );
        expect(
          tester.getSize(surface).height,
          BusyBooksSizes.sidebarComfortableRecordHeight,
        );
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(surface).height,
          greaterThan(BusyBooksSizes.sidebarComfortableRecordHeight),
        );
        await tester.tap(find.byTooltip('More Actions · A'));
        await tester.pumpAndSettle();
        expect(model.forgotten, ['A']);
        final previousY = tester.getTopLeft(second).dy;
        switch (input) {
          case 'right click':
            await tester.tap(
              second,
              buttons: kSecondaryMouseButton,
              kind: PointerDeviceKind.mouse,
            );
          case 'keyboard':
            tester
                .widget<InkWell>(
                  find
                      .descendant(of: second, matching: find.byType(InkWell))
                      .first,
                )
                .focusNode!
                .requestFocus();
            await tester.pump();
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.f10);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          case 'overflow':
            await tester.tap(
              find.byTooltip('More Actions · ${_PendingRecent.title}'),
            );
        }
        await tester.pumpAndSettle();
        expect(menus, 2);
        model.releaseRemoval.complete();
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey(('book', 'A'))), findsNothing);
        expect(tester.getTopLeft(second).dy, lessThan(previousY));
        answer.complete(
          entries.last.indexWhere(
            (row) => row['label'] == 'Remove from Recent',
          ),
        );
        await tester.pumpAndSettle();
        expect(model.forgotten, ['A', 'B']);
        expect(find.byKey(const ValueKey(('book', 'C'))), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final historical in [false, true]) {
    testWidgets(
      'Home and current reading data are independent of historical files (present: $historical)',
      (tester) => _profileHome(tester, historical),
    );
  }
  testWidgets('Home retains current errors and pending Move Book recovery', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          busyBooksRouting,
          workspaceControllerProvider.overrideWith(_RecoveryState.new),
          startupAppSettingsProvider.overrideWithValue(
            StartupAppSettings(AppSettings(), _SettingsStore()),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const WelcomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    _expectHomeActions();
    expect(find.byType(BusyBooksStatusBox), findsOneWidget);
    expect(find.textContaining('Reading data is unavailable'), findsOneWidget);
    expect(
      find.text(
        '/fixtures/source.epub → /fixtures/destination.epub · verified',
      ),
      findsOneWidget,
    );
  });

  test(
    'Current reading schema migration ignores unrelated historical files',
    () async {
      final owned = await Directory.systemTemp.createTemp(
        'busybooks-current-migration-',
      );
      final profile = p.join(owned.path, 'profile');
      final preserved = await HistoricalFilesFixture.create(
        profile,
        present: true,
      );
      ReadingDataStore? store;
      const anchor = {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0};
      try {
        final original = await File('test/fixtures/reflowable.epub')
            .copy(p.join(owned.path, 'original.epub'));
        final id = sha256.convert(await original.readAsBytes()).toString();
        final current = sqlite3.open(p.join(profile, 'reading-data.sqlite'));
        try {
          current.execute('PRAGMA foreign_keys=ON');
          expect(current.select('PRAGMA foreign_keys').single.values.single, 1);
          current.execute(
            'CREATE TABLE records(id TEXT PRIMARY KEY,kind TEXT NOT NULL,book_id TEXT,json TEXT NOT NULL)',
          );
          current.execute(
            'CREATE TABLE metadata(key TEXT PRIMARY KEY,json TEXT NOT NULL)',
          );
          for (final record in [
            {
              'id': id,
              'kind': 'book',
              'title': 'Current schema book',
              'format': 'epub',
              'paths': [original.path],
              'anchor': anchor,
              'progress': .37,
            },
            {
              'id': 'annotation-current-migration',
              'kind': 'annotation',
              'bookId': id,
              'annotationKind': 'bookmark',
              'anchor': anchor,
              'text': '',
              'note': 'Current schema note',
              'color': 'yellow',
              'created': 1,
            },
            {
              'id': 'recent-current-migration',
              'kind': 'recent',
              'resourceKind': 'book',
              'bookId': id,
              'opened': 2,
            },
          ]) {
            current.execute(
              'INSERT INTO records(id,kind,book_id,json) VALUES(?,?,?,?)',
              [
                record['id'],
                record['kind'],
                record['kind'] == 'annotation' ? id : null,
                jsonEncode(record),
              ],
            );
          }
          current.execute('PRAGMA user_version=1');
        } finally {
          current.close();
        }
        store = await ReadingDataStore.open(profile);
        final snapshot = await store.execute(const LoadSnapshot());
        expect(snapshot.collections, isEmpty);
        expect(snapshot.moves, isEmpty);
        expect(snapshot.recent.single.resourceId, id);
        expect((await store.execute(LoadBook(id))).anchor, anchor);
        expect(
          (await store.execute(LoadAnnotations(id))).single.note,
          'Current schema note',
        );
        await store.close();
        final migrated = sqlite3.open(p.join(profile, 'reading-data.sqlite'));
        try {
          migrated.execute('PRAGMA foreign_keys=ON');
          expect(
            migrated.select('PRAGMA foreign_keys').single.values.single,
            1,
          );
          expect(
            migrated.select('PRAGMA user_version').single.values.single,
            2,
          );
          expect(migrated.select('SELECT path,status FROM locations').single, {
            'path': original.path,
            'status': 'unverified',
          });
        } finally {
          migrated.close();
        }
        await preserved.verifyUnchanged();
      } finally {
        await store?.close();
        preserved.close();
        await owned.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'Home offers book and database collection actions and typed Recent',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            busyBooksRouting,
            workspaceControllerProvider.overrideWith(_WelcomeState.new),
            startupAppSettingsProvider.overrideWithValue(
              StartupAppSettings(AppSettings(), _SettingsStore()),
            ),
          ],
          child: MaterialApp(
            theme: buildBusyBooksTheme(
              brightness: Brightness.light,
              accentColor: busyBooksDefaultAccentColor,
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const WelcomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('welcome-open-book')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('welcome-create-collection')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('welcome-open-collection')),
        findsOneWidget,
      );
      expect(find.text('Standalone book'), findsOneWidget);
      expect(find.text('Independent collection'), findsOneWidget);
      expect(find.text('Book · /fixtures/book.epub'), findsOneWidget);
      expect(find.text('/fixtures/collection'), findsNothing);
      expect(find.text('Collection'), findsOneWidget);
      expect(find.text('Welcome'), findsNothing);
      expect(find.textContaining('Import'), findsNothing);
      final registry = BusyBooksCommandCatalog.metadata;
      expect(registry.commands.any((c) => c.id.contains('import')), isFalse);
      for (final id in [
        BusyBooksCommandIds.open,
        BusyBooksCommandIds.openCollection,
        BusyBooksCommandIds.createCollection,
        BusyBooksCommandIds.addBooks,
      ]) {
        expect(registry[id], isNotNull);
      }
    },
  );
  testWidgets('a result invalidated by close restores the original reader', (
    tester,
  ) async {
    final model = _NavigationState();
    final scope = ProviderContainer.test(
      overrides: [
        busyBooksRouting,
        workspaceControllerProvider.overrideWith(() => model),
        readerControllerProvider.overrideWith(_NavigationReader.new),
      ],
    );
    final router = scope.read(appRouterProvider);
    final reader = scope.read(readerControllerProvider.notifier);
    final workspace = scope.read(workspaceControllerProvider.notifier);
    model.first.complete();
    model.second.complete();
    final source = await workspace.openPath('/fixtures/a.epub');
    final id = source.books.single.id;
    await reader.open(id);
    router.go('/read/$id');
    final guard = NavigationGuard(
      router,
      canActivate: () => reader.stateBookId == id,
    );
    try {
      final result = await WorkspaceNavigation(
        scope,
        guard,
      ).open(() => workspace.preparePath('/fixtures/b.epub'));
      expect(result, isFalse);
      expect(router.routeInformationProvider.value.uri.path, '/read/$id');
      expect(scope.read(workspaceControllerProvider).openedBook!.id, id);
      expect(scope.read(readerControllerProvider).bookId, id);
      expect(scope.read(readerControllerProvider).ready, isTrue);
    } finally {
      guard.dispose();
    }
  });

  testWidgets(
    'queued opens finish after their originating Welcome route is disposed',
    (tester) async {
      final model = _NavigationState();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(readerChannel, (_) async => null);
      addTearDown(
        () => messenger.setMockMethodCallHandler(readerChannel, null),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            busyBooksRouting,
            workspaceControllerProvider.overrideWith(() => model),
            readerControllerProvider.overrideWith(_NavigationReader.new),
            startupAppSettingsProvider.overrideWithValue(
              StartupAppSettings(AppSettings(), _SettingsStore()),
            ),
          ],
          child: Consumer(
            builder: (context, ref, _) => MaterialApp.router(
              theme: buildBusyBooksTheme(
                brightness: Brightness.light,
                accentColor: busyBooksDefaultAccentColor,
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: ref.watch(appRouterProvider),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final origin = tester.element(find.byType(WelcomeScreen));
      final originRef = origin as WidgetRef;
      final container = ProviderScope.containerOf(origin, listen: false);
      final a = openPaths(origin, originRef, paths: ['/fixtures/a.epub']);
      final b = openPaths(origin, originRef, paths: ['/fixtures/b.epub']);
      model.first.complete();
      await tester.pumpAndSettle();
      expect(origin.mounted, isFalse);
      expect(
        container
            .read(appRouterProvider)
            .routeInformationProvider
            .value
            .uri
            .path,
        '/read/${'a'.padRight(64, 'a')}',
      );
      model.second.complete();
      await tester.pumpAndSettle();
      await Future.wait([a, b]);
      expect(
        container
            .read(appRouterProvider)
            .routeInformationProvider
            .value
            .uri
            .path,
        '/read/${'b'.padRight(64, 'b')}',
      );
      expect(
        container.read(workspaceControllerProvider).workspace!.path,
        '/fixtures/b.epub',
      );
      expect(
        container.read(readerControllerProvider).bookId,
        'b'.padRight(64, 'b'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'queued file opens reject an unrelated excursion after an owned predecessor',
    (tester) async {
      final model = _NavigationState();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(readerChannel, (_) async => null);
      addTearDown(
        () => messenger.setMockMethodCallHandler(readerChannel, null),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            busyBooksRouting,
            workspaceControllerProvider.overrideWith(() => model),
            readerControllerProvider.overrideWith(_NavigationReader.new),
            startupAppSettingsProvider.overrideWithValue(
              StartupAppSettings(AppSettings(), _SettingsStore()),
            ),
          ],
          child: Consumer(
            builder: (context, ref, _) => MaterialApp.router(
              theme: buildBusyBooksTheme(
                brightness: Brightness.light,
                accentColor: busyBooksDefaultAccentColor,
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              routerConfig: ref.watch(appRouterProvider),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final origin = tester.element(find.byType(WelcomeScreen));
      final originRef = origin as WidgetRef;
      final container = ProviderScope.containerOf(origin, listen: false);
      final router = container.read(appRouterProvider);
      final a = openPaths(origin, originRef, paths: ['/fixtures/a.epub']);
      final b = openPaths(origin, originRef, paths: ['/fixtures/b.epub']);
      model.first.complete();
      await tester.pumpAndSettle();
      final firstRoute = '/read/${'a'.padRight(64, 'a')}';
      expect(router.routeInformationProvider.value.uri.path, firstRoute);
      expect(origin.mounted, isFalse);

      router.go('/workspace');
      router.go(firstRoute);
      model.second.complete();
      await tester.pumpAndSettle();
      await Future.wait([a, b]);
      expect(router.routeInformationProvider.value.uri.path, firstRoute);
      expect(
        container.read(workspaceControllerProvider).workspace!.path,
        '/fixtures/a.epub',
      );
      expect(
        container.read(readerControllerProvider).bookId,
        'a'.padRight(64, 'a'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
