import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_theme.dart';
import 'package:busybooks/src/app/busybooks_app.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/busybooks_main_menu.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keymap_controller.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/book_workspace/presentation/book_workspace_screen.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/presentation/reader_screen.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';

import 'annotation_store_gate.dart';
import 'reader_fixture.dart';
import 'widget_worker.dart';

Widget sidebarApplication(
  ReaderFixture f, {
  bool routed = false,
  TextDirection direction = TextDirection.ltr,
  double scale = 1,
}) {
  final defaults = BusyBooksCommandCatalog.create(
    executions: {
      BusyBooksCommandIds.outline: () =>
          f.sidebarController.selectPanel(BookSidebarPanel.outline),
      BusyBooksCommandIds.annotations: () =>
          f.sidebarController.selectPanel(BookSidebarPanel.annotations),
      BusyBooksCommandIds.thumbnails: () =>
          f.sidebarController.selectPanel(BookSidebarPanel.thumbnails),
      BusyBooksCommandIds.readerBooks: () =>
          f.sidebarController.selectPanel(BookSidebarPanel.books),
      BusyBooksCommandIds.search: () =>
          f.searchController.open(category: BookSearchCategory.bookText),
      BusyBooksCommandIds.previous: () => f.reader.send('previous'),
      BusyBooksCommandIds.next: () => f.reader.send('next'),
    },
  );
  final registry = effectiveCommandRegistry(defaults, {
    BusyBooksCommandIds.outline: const BusyBooksKeyBinding(
      LogicalKeyboardKey.f8,
      control: true,
      shift: true,
      alt: true,
    ),
  });
  final router = routed ? f.container.read(appRouterProvider) : null;
  if (router != null) router.go('/read/${f.state.bookId}');
  Widget builder(BuildContext c, Widget? child) =>
      BusyBooksCommandRegistryScope(
        registry: registry,
        child: Directionality(
          textDirection: direction,
          child: MediaQuery(
            data: MediaQuery.of(c)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
      );
  if (router == null) {
    return readerTestApplication(
      f,
      home: BookWorkspaceScreen(id: f.state.bookId!),
      builder: builder,
    );
  }
  return UncontrolledProviderScope(
    container: f.container,
    child: MaterialApp.router(
      theme: buildBusyBooksTheme(
        brightness: Brightness.light,
        accentColor: const Color(0xff3584e4),
      ),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: builder,
      routerConfig: router,
    ),
  );
}

Widget readerTestApplication(
  ReaderFixture f, {
  required Widget home,
  TransitionBuilder? builder,
  Brightness brightness = Brightness.light,
}) => UncontrolledProviderScope(
  container: f.container,
  child: MaterialApp(
    theme: buildBusyBooksTheme(
      brightness: brightness,
      accentColor: const Color(0xff3584e4),
    ),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: builder,
    home: home,
  ),
);

class HeaderWindow implements NativeWindowController {
  final listeners = <WindowListener>[];
  bool fullScreen = false;
  @override
  void addListener(WindowListener l) => listeners.add(l);
  @override
  void removeListener(WindowListener l) => listeners.remove(l);
  @override
  Future<void> setPreventClose(bool value) async {}
  @override
  Future<bool> isFullScreen() async => fullScreen;
  @override
  Future<void> setFullScreen(bool value) async {
    fullScreen = value;
  }

  @override
  Future<void> close() async {}
}

/// A PDF at a known bookmark location with injectable annotation write failures.
Future<(ReaderFixture, AnnotationStoreGate)> createBookmarkReader() async {
  late AnnotationStoreGate gate;
  final fixture = await ReaderFixture.create(
    'text.pdf',
    windowControls: WindowControlService(nativeWindow: HeaderWindow()),
    wrapStore: (store) => gate = AnnotationStoreGate(store),
  );
  await fixture.checkedEvent('location', {
    'anchor': {'page': 0},
  });
  return (fixture, gate);
}

Future<void> mountHeaderApplication(
  WidgetTester tester,
  ReaderFixture f,
  String route, {
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(1200, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const input = MethodChannel('com.busybooks.app/asset_input');
  const yaru = MethodChannel('yaru_window');
  const events = EventChannel('yaru_window/events');
  messenger.setMockMethodCallHandler(input, (_) async => null);
  messenger.setMockMethodCallHandler(
    yaru,
    (c) async => c.method == 'state' ? <String, Object?>{} : null,
  );
  messenger.setMockStreamHandler(
    events,
    MockStreamHandler.inline(onListen: (_, sink) {}),
  );
  addTearDown(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel(nativeMenuChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(input, null);
    messenger.setMockMethodCallHandler(yaru, null);
    messenger.setMockStreamHandler(events, null);
  });
  f.container.read(appRouterProvider).go(route);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: f.container,
      child: const BusyBooksApp(),
    ),
  );
  await pumpUntilWorker(tester, () {
    final path = f.container
        .read(appRouterProvider)
        .routeInformationProvider
        .value
        .uri
        .path;
    if (path.startsWith('/read/')) {
      return find.byType(ReadingContent).evaluate().isNotEmpty;
    }
    return true;
  }, settle: settle);
}

List<Map> nativeLeaves(List entries) {
  final result = <Map>[];
  for (final entry in entries) {
    result.add(entry as Map);
    if (entry['children'] is List) {
      result.addAll(nativeLeaves(entry['children'] as List));
    }
  }
  return result;
}

Future<void> mainMenuSelect(
  WidgetTester tester,
  String? label, {
  List<List<Map>>? snapshots,
  String tooltip = 'Main Menu',
}) async {
  const channel = MethodChannel(nativeMenuChannelName);
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'show') return null;
        final entries = nativeLeaves(
          (call.arguments as Map)['entries'] as List,
        );
        snapshots?.add(entries);
        return label == null
            ? null
            : entries.indexWhere((e) => e['label'] == label);
      });
  await tester.tap(find.byTooltip(tooltip));
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<List<Map>> chooseNativeMenu(
  WidgetTester tester,
  Finder trigger,
  String? label, {
  bool settle = true,
}) async {
  final previousPlatform = debugDefaultTargetPlatformOverride;
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  try {
    var entries = <Map>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(nativeMenuChannelName), (
          call,
        ) async {
          if (call.method != 'show') return null;
          entries = nativeLeaves((call.arguments as Map)['entries'] as List);
          return label == null
              ? null
              : entries.indexWhere((e) => e['label'] == label);
        });
    await tester.tap(trigger);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
    return entries;
  } finally {
    debugDefaultTargetPlatformOverride = previousPlatform;
  }
}

Future<void> disposeHeaderApplication(
  WidgetTester tester,
  ReaderFixture f,
) async {
  await tester.pumpWidget(const SizedBox());
  await runWorkerAction(tester, f.dispose);
  debugDefaultTargetPlatformOverride = null;
}

Finder headerButton(String label) => find.byWidgetPredicate(
  (w) => w is BusyBooksHeaderIconButton && w.tooltip == label,
);
BusyBooksCommandRegistry appCommands(WidgetTester tester) =>
    BusyBooksCommandRegistryScope.read(
      tester.element(find.byType(BusyBooksMainMenuButton)),
    )!;
Future<void> closeActionError(WidgetTester tester) async {
  await pumpUntilWorker(tester, () => find.text('Error').evaluate().isNotEmpty);
  await tester.tap(find.text('Close'));
  await tester.pumpAndSettle();
}
