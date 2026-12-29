import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';
import 'package:yaru/yaru.dart';

import 'src/app/app_router.dart';
import 'src/app/app_settings.dart';
import 'src/app/busybooks_app.dart';
import 'src/app/startup_failure.dart';
import 'src/app/startup_path.dart';
import 'src/app/system_accent.dart';
import 'src/library/data/library_store.dart';
import 'src/platform/app_directories.dart';
import 'src/platform/app_platform.dart';
import 'src/platform/ipad_documents.dart';
import 'src/platform/gtk_animation_settings_service.dart';
import 'src/platform/gtk_header_icon_service.dart';
import 'src/platform/gtk_window_preferences_service.dart';
import 'src/platform/linux_gtk_accent_service.dart';
import 'src/platform/linux_gtk_settings_notifications.dart';
import 'src/platform/windows_appearance_service.dart';
import 'src/workspace/workspace_controller.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await _bootstrap(args);
  } catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(exception: error, stack: stack),
    );
    runApp(BusyBooksStartupFailure(error: error, retry: () => main(args)));
  }
}

Future<void> initializeWindow() async {
  if (!hasDesktopHost || !(Platform.isLinux || Platform.isWindows)) return;
  if (Platform.isLinux) initializeLinuxGtkSettingsNotifications();
  await windowManager.ensureInitialized();
  await windowManager.setMinimumSize(const Size(640, 560));
  if (Platform.isLinux) await YaruWindow.ensureInitialized();
}

Future<void> _bootstrap(List<String> args) async {
  await initializeWindow();
  final directory = await busyBooksDataDirectory();
  final settingsStore = JsonFileLocalSettingsStore(
    p.join(directory.path, 'settings.json'),
  );
  final store = await ReadingDataStore.open(
    directory.path,
    documents: Platform.isIOS ? IPadDocuments.instance : null,
  );
  var presented = false;
  LinuxAccentCoordinator? accent;
  WindowsAppearanceService? windowsAppearance;
  GtkHeaderIconService? icons;
  try {
    final settings = await StartupAppSettings.load(
      settingsStore,
      database: store,
    );
    if (Platform.isLinux) {
      accent = LinuxAccentCoordinator(
        sources: [const LinuxGtkAccentService(), const LinuxPortalAppearance()],
      );
      await accent.initialize();
      icons = GtkHeaderIconService();
      await icons.initialize();
    }
    final chrome = Platform.isLinux
        ? await Future.wait<Object?>([
            const GtkAnimationSettingsService().getAnimationsEnabled(),
            const GtkWindowPreferencesService().load(),
          ])
        : [null, null];
    if (Platform.isWindows) {
      windowsAppearance = WindowsAppearanceService();
      await windowsAppearance.initialize();
      await windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );
    }
    runApp(
      ProviderScope(
        overrides: [
          busyBooksRouting,
          startupAppSettingsProvider.overrideWithValue(settings),
          readingDataStoreProvider.overrideWith((ref) {
            if (isIPad) ref.onDispose(() => unawaited(store.close()));
            return store;
          }),
          if (hasDesktopHost)
            startupPathsProvider.overrideWithValue(
              args.where((x) => !x.startsWith('--')).toList(),
            ),
          initialGtkAnimationsEnabledProvider.overrideWithValue(
            chrome[0] as bool?,
          ),
          initialGtkWindowPreferencesProvider.overrideWithValue(
            chrome[1] as GtkWindowPreferences?,
          ),
          if (icons case final icons?)
            gtkHeaderIconServiceProvider.overrideWith((ref) {
              ref.onDispose(icons.dispose);
              return icons;
            }),
          initialSystemAccentColorProvider.overrideWithValue(
            windowsAppearance?.color ??
                accent?.color ??
                busyBooksDefaultAccentColor,
          ),
          if (windowsAppearance case final windowsAppearance?)
            systemAccentColorProvider.overrideWith((ref) {
              ref.onDispose(() => unawaited(windowsAppearance.dispose()));
              return windowsAppearance.colors;
            }),
          if (accent case final accent?)
            linuxAccentCoordinatorProvider.overrideWith((ref) {
              ref.onDispose(() => unawaited(accent.dispose()));
              return accent;
            }),
        ],
        child: const BusyBooksApp(),
      ),
    );
    presented = true;
  } finally {
    if (!presented) {
      icons?.dispose();
      await Future.wait([
        if (accent != null) accent.dispose(),
        if (windowsAppearance != null) windowsAppearance.dispose(),
        store.close(),
      ]);
    }
  }
}
