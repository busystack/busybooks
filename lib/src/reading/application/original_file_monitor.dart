import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../../library/data/file_identity.dart';
import '../../library/data/reading_operations.dart';
import '../../platform/ipad_documents.dart';

/// Verifies the handoff from storage and follows replacements of the original.
/// A stopped monitor cannot install a late subscription or rearm its timers.
final class OriginalFileMonitor {
  StreamSubscription<FileSystemEvent>? _fileWatch;
  Timer? _fileCheck, _filePoll;

  int _generation = 0;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<String>? _providerChanges;
  String? _token;
  static int _watchId = 0;

  Future<void> stop() async {
    ++_generation;
    _fileCheck?.cancel();
    _filePoll?.cancel();
    final watch = _fileWatch;
    _fileWatch = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    final changes = _providerChanges, token = _token;
    _providerChanges = null;
    _token = null;
    await Future.wait([
      if (watch != null) watch.cancel(),
      if (changes != null) changes.cancel(),
      if (token != null) IPadDocuments.instance.cancel(token),
    ]);
  }

  Future<void> watch(
    PreparedPublication descriptor, {
    String? bookId,
    required bool Function() isCurrent,
    required Future<void> Function() onChanged,
  }) async {
    final generation = ++_generation;
    bool current() => generation == _generation && isCurrent();
    if (descriptor.document case final grant?) {
      final token = _token = 'watch:${++_watchId}';
      final broker = IPadDocuments.instance;
      // Revalidation finishes by reading the current original again while
      // installing a fresh presenter. Coalesce bursts from a provider so
      // competing checks cannot cancel each other's preparation.
      var checking = false;
      void checkSource() {
        if (!current() || checking) return;
        _fileCheck?.cancel();
        _fileCheck = Timer(const Duration(milliseconds: 200), () async {
          if (!current()) return;
          checking = true;
          try {
            await onChanged();
          } finally {
            checking = false;
          }
        });
      }

      _providerChanges = broker.changes
          .where((value) => value == token)
          .listen((_) => checkSource());
      _lifecycle = AppLifecycleListener(onResume: checkSource);
      await broker.watch(grant, bookId!, token);
      return;
    }
    final path = descriptor.path;
    final original = File(path);
    var observed = await original.stat();
    var instance = fileInstance(path);
    if (!current()) return;
    if (observed.type != FileSystemEntityType.file ||
        descriptor.sourceInstance != instance ||
        descriptor.sourceSize != observed.size ||
        descriptor.sourceModified != observed.modified.microsecondsSinceEpoch ||
        descriptor.sourceChanged != observed.changed.microsecondsSinceEpoch) {
      throw const FileSystemException(
        'Original changed before reader initialization',
      );
    }
    void changed() {
      if (!current()) return;
      _fileCheck?.cancel();
      _fileCheck = Timer(const Duration(milliseconds: 250), () {
        if (current()) unawaited(onChanged());
      });
    }

    Future<void> check() async {
      if (!current()) {
        return;
      }
      try {
        final stat = await original.stat(), identity = fileInstance(path);
        if (!current()) return;
        if (stat.type != observed.type ||
            stat.size != observed.size ||
            stat.modified != observed.modified ||
            stat.changed != observed.changed ||
            identity != instance) {
          observed = stat;
          instance = identity;
          changed();
        }
      } catch (_) {
        if (current()) changed();
      }
    }

    // Poll even when native watching is available: rename replacement can leave
    // a watch attached to the old inode, and some filesystems omit events.
    _filePoll = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(check()),
    );
    try {
      _fileWatch = original.watch().listen(
        (_) => changed(),
        onError: (Object _) => changed(),
      );
    } catch (_) {
      /* The instance-aware poll remains active. */
    }
    // Close the setup window before handing any pathname to native code.
    final stat = await original.stat();
    if (!current()) return;
    if (fileInstance(path) != instance ||
        stat.size != observed.size ||
        stat.modified != observed.modified ||
        stat.changed != observed.changed) {
      throw const FileSystemException(
        'Original changed while installing its watch',
      );
    }
  }
}
