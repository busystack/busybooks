import 'dart:async';

import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keymap_controller.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/core/reading_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store implements LocalSettingsStore {
  final values = <Map<String, dynamic>>[];
  final gate = Completer<void>();
  @override
  Future<Map<String, dynamic>> load() async => {'theme': 'dark'};
  @override
  Future<void> save(Map<String, dynamic> json) async {
    if (values.isEmpty) {
      values.add({...json});
      await gate.future;
    } else {
      values.add({...json});
    }
  }
}

void main() {
  test(
    'partial profiles and legacy sidebar choices normalize independently',
    () {
      final settings = AppSettings({
        'reading': {'size': 23.5},
        'pdfReading': {'color': 'dark', 'zoom': 'invalid'},
        'comicReading': {'spread': true},
        'readerPanel': 'marks',
      });
      expect(settings.appearanceFor(ReadingProfile.reflowable), {
        ...defaultReadingAppearance,
        'size': 23.5,
      });
      expect(settings.appearanceFor(ReadingProfile.pdf), {
        ...defaultPdfAppearance,
        'color': 'dark',
      });
      expect(settings.appearanceFor(ReadingProfile.comic), {
        ...defaultComicAppearance,
        'spread': true,
      });
      expect(settings.data['readerPanel'], 'annotations');
      expect(
        AppSettings({'readerPanel': 'search'}).data['readerPanel'],
        'outline',
      );
      expect(AppSettings(settings.data).data, settings.data);
    },
  );

  test(
    'shortcut failure keeps the assignment for retry and rejects stale editors',
    () async {
      final store = _Store();
      final scope = ProviderContainer.test(
        overrides: [
          startupAppSettingsProvider.overrideWithValue(
            StartupAppSettings(AppSettings(), store),
          ),
        ],
      );
      final editor = scope.read(keymapControllerProvider.notifier);
      final original = scope
          .read(appSettingsControllerProvider)
          .shortcutOverrides;
      const id = BusyBooksCommandIds.open;
      const binding = BusyBooksKeyBinding(LogicalKeyboardKey.f8);
      final pending = editor.update(id, binding, expected: original);
      final current = scope
          .read(appSettingsControllerProvider)
          .shortcutOverrides;
      expect(current[id], binding);
      expect(current.clear, throwsUnsupportedError);
      expect(
        (await editor.update(id, null, expected: original)).status,
        KeymapUpdateStatus.changed,
      );
      store.gate.completeError(StateError('Failed to save'));
      expect((await pending).status, KeymapUpdateStatus.failed);
      expect(scope.read(keymapControllerProvider), KeymapUpdateStatus.failed);
      await editor.retry();
      expect(scope.read(keymapControllerProvider), KeymapUpdateStatus.saved);
      expect(store.values.last['shortcuts'][id], binding.toJson());
      expect(await editor.resetAll(), isTrue);
      expect(store.values.last['shortcuts'], isEmpty);
    },
  );

  test(
    'queued preference writes finish in order after their provider is disposed',
    () async {
      final store = _Store();
      final container = ProviderContainer(
        overrides: [
          startupAppSettingsProvider.overrideWithValue(
            StartupAppSettings(AppSettings(), store),
          ),
        ],
      );
      final controller = container.read(appSettingsControllerProvider.notifier);
      final one = controller.update({'theme': 'dark'}),
          two = controller.update({'readerSidebar': true});
      await Future<void>.delayed(Duration.zero);
      container.dispose();
      store.gate.complete();
      await Future.wait([one, two]);
      expect(store.values, hasLength(2));
      expect(store.values.last['readerSidebar'], true);
      expect(store.values.last['theme'], 'dark');
    },
  );
  test(
    'reading defaults save failures revert only their own optimistic revision',
    () async {
      final store = _Store(),
          container = ProviderContainer(
            overrides: [
              startupAppSettingsProvider.overrideWithValue(
                StartupAppSettings(AppSettings(), store),
              ),
            ],
          );
      addTearDown(container.dispose);
      final controller = container.read(appSettingsControllerProvider.notifier);
      final operation = controller.updateReadingDefaults(
        ReadingProfile.reflowable,
        {
          ...defaultReadingAppearance,
          'font': {'family': 'Named'},
          'publisher': false,
        },
      );
      expect(
        container
            .read(appSettingsControllerProvider)
            .appearanceFor(ReadingProfile.reflowable)['font'],
        {'family': 'Named'},
      );
      final error = expectLater(operation, throwsStateError);
      await Future<void>.delayed(Duration.zero);
      store.gate.completeError(StateError('Fixture save failure'));
      await error;
      expect(
        container
            .read(appSettingsControllerProvider)
            .appearanceFor(ReadingProfile.reflowable)['font'],
        'serif',
      );
      await controller.updateReadingDefaults(ReadingProfile.reflowable, {
        ...defaultReadingAppearance,
        'font': {'family': 'Named'},
        'publisher': false,
      });
      expect(
        container
            .read(appSettingsControllerProvider)
            .appearanceFor(ReadingProfile.reflowable)['font'],
        {'family': 'Named'},
      );
    },
  );
  test(
    'saved appearance is available on first provider read and writes serialize',
    () async {
      final store = _Store(),
          initial = await StartupAppSettings.load(store),
          container = ProviderContainer(
            overrides: [startupAppSettingsProvider.overrideWithValue(initial)],
          );
      addTearDown(container.dispose);
      expect(
        container.read(appSettingsControllerProvider).themeMode,
        ThemeMode.dark,
      );
      final controller = container.read(appSettingsControllerProvider.notifier);
      final one = controller.update({'theme': 'light'}),
          two = controller.update({'grid': false});
      await Future<void>.delayed(Duration.zero);
      expect(store.values, hasLength(1));
      store.gate.complete();
      await Future.wait([one, two]);
      expect(store.values.last['theme'], 'light');
      expect(store.values.last['grid'], false);
    },
  );
}
