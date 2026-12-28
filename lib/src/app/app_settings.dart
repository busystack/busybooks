// Ordered settings persistence and startup handoff adapted from BusyMark.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/atomic_file_writer.dart';
import '../core/reading_preferences.dart';
import '../library/data/library_store.dart';
import '../library/data/reading_operations.dart';
import '../library/domain/immutable_json.dart';
import 'shortcut_binding.dart';

class AppSettings {
  AppSettings([Map<String, dynamic>? value])
    : data = immutableJson(normalizeAppPreferences(value ?? {}));
  final Map<String, dynamic> data;
  bool get workspaceSidebarOpen => data['sidebar'] == true;
  ThemeMode get themeMode => switch (data['theme']) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
  Map<String, dynamic> appearanceFor(ReadingProfile profile) =>
      data[profile.key] as Map<String, dynamic>;

  late final Map<String, BusyBooksKeyBinding?> shortcutOverrides =
      Map.unmodifiable({
        for (final e in (data['shortcuts'] as Map? ?? {}).entries)
          if (e.value == null)
            e.key.toString(): null
          else if (BusyBooksKeyBinding.fromJson(e.value) case final binding?)
            e.key.toString(): binding,
      });
  AppSettings copy(Map<String, dynamic> changes) =>
      AppSettings({...data, ...changes});
}

abstract class LocalSettingsStore {
  Future<Map<String, dynamic>> load();
  Future<void> save(Map<String, dynamic> json);
}

class JsonFileLocalSettingsStore implements LocalSettingsStore {
  JsonFileLocalSettingsStore(this.path);
  final String path;
  bool _damaged = false;
  @override
  Future<Map<String, dynamic>> load() async {
    final file = File(path);
    if (!await file.exists()) return {};
    try {
      if (await file.length() > 4 * 1024 * 1024) {
        throw const FormatException('Settings exceed resource limit');
      }
      return (jsonDecode(await file.readAsString()) as Map)
          .cast<String, dynamic>();
    } catch (_) {
      _damaged = true;
      rethrow;
    }
  }

  @override
  Future<void> save(Map<String, dynamic> json) async {
    await File(path).parent.create(recursive: true);
    if (_damaged && await File(path).exists()) {
      await File(path)
          .copy('$path.damaged-${DateTime.now().microsecondsSinceEpoch}');
      _damaged = false;
    }
    await const AtomicFileWriter().writeBytes(
      path,
      utf8.encode(const JsonEncoder.withIndent('  ').convert(json)),
      overwrite: true,
    );
  }
}

class StartupAppSettings {
  StartupAppSettings(this.settings, this.store, [this.error]);
  final AppSettings settings;
  final LocalSettingsStore store;
  final Object? error;
  static Future<StartupAppSettings> load(
    LocalSettingsStore store, {
    ReadingDataStore? database,
  }) async {
    final pending = await database?.pendingPreferences();
    Map<String, dynamic>? saved;
    try {
      saved = await store.load();
    } catch (e) {
      if (pending == null) return StartupAppSettings(AppSettings(), store, e);
    }
    if (pending != null) {
      final id = pending.id;
      // A crash between file publication and acknowledgement can leave a
      // pending row even though the file already contains subsequent edits.
      // Pre-versioned rows have no ID and still require one replay.
      if (id == null || saved?['_restoreId'] != id) {
        saved = pending.values;
        await store.save(saved);
      }
      await database!.acknowledgePreferences(id);
    }
    return StartupAppSettings(AppSettings(saved), store);
  }
}

final startupAppSettingsProvider = Provider<StartupAppSettings>(
  (ref) => throw StateError('Startup settings were not injected'),
);

class AppSettingsController extends Notifier<AppSettings> {
  Future<void> _tail = Future.value();
  Object? _saveError;
  ({ReadingDataStore database, String id})? _restore;
  @override
  AppSettings build() => ref.read(startupAppSettingsProvider).settings;
  Future<void> applyRestoredPreferences(ReadingDataStore database) async {
    final pending = await database.pendingPreferences();
    if (pending == null || pending.id == null) {
      throw StateError('The restored preferences have no revision.');
    }
    _restore = (database: database, id: pending.id!);
    await update(pending.values);
  }

  Future<void> update(Map<String, dynamic> changes) {
    state = state.copy(changes);
    final snapshot = state.data,
        store = ref.read(startupAppSettingsProvider).store;
    final restore = _restore;
    final save = _tail.then((_) async {
      if (restore == null) return store.save(snapshot);
      await store.save({...snapshot, '_restoreId': restore.id});
      await restore.database.acknowledgePreferences(restore.id);
      if (_restore == restore) _restore = null;
    });
    _tail = save
        .then<void>((_) {
          _saveError = null;
        })
        .catchError((Object error) {
          _saveError = error;
        });
    return save;
  }

  Future<void> updateReadingDefaults(
    ReadingProfile profile,
    Map<String, dynamic> appearance,
  ) async {
    final before = state;
    final operation = update({profile.key: appearance});
    final snapshot = state;
    try {
      await operation;
    } catch (_) {
      if (ref.mounted && identical(state, snapshot)) state = before;
      rethrow;
    }
  }

  Future<void> flush() async {
    await _tail;
    if (_saveError != null) {
      await update({});
    }
  }
}

final appSettingsControllerProvider =
    NotifierProvider<AppSettingsController, AppSettings>(
      AppSettingsController.new,
    );
