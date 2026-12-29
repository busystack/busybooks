import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../core/reading_preferences.dart';
import '../../core/typography.dart';
import '../../library/domain/book_edit.dart';
import '../../workspace/workspace_controller.dart';
import '../fonts/reading_font_service.dart';
import 'reader_session.dart';
import 'reader_state.dart';

/// Serializes preference edits and renderer acknowledgements. A superseding
/// change owns the next write. A failed render or save restores the last
/// committed appearance if this session is still visible.
final class ReaderAppearance {
  ReaderAppearance(
    this.host,
    this.ref, {
    required this.dark,
    required this.canRender,
    required this.failure,
    required this.onResult,
  });
  final ReaderPresentationHost host;
  final Ref ref;
  final String Function() failure;
  final bool Function() dark, canRender;
  final void Function(ReaderOperation, Object?, {AppearanceChange? change})
  onResult;

  Future<void> get settled => _appearanceTail;
  void deferRender() => _appearanceNeedsReconcile = true;
  void hide() {
    _appearanceNeedsReconcile |=
        _appearanceIntent != null || _appearanceResults.isNotEmpty;

    invalidate();
  }

  void acknowledge(Map<String, dynamic> msg) {
    final pending = _appearanceResults.remove(msg['request']);
    if (pending != null && !pending.isCompleted) {
      if (msg['message'] is String) {
        pending.completeError(StateError(msg['message'] as String));
      } else {
        pending.complete();
      }
    }
  }

  bool get _ready =>
      host.snapshot.bookId != null &&
      host.snapshot.ready &&
      host.snapshot.error == null &&
      !host.suspended;
  ReadingProfile get _profile => ReadingProfile.forFormat(host.book?.format);
  Map<String, dynamic> get value =>
      host.book?.appearance ??
      ref.read(appSettingsControllerProvider).appearanceFor(_profile);
  AppearanceRules get rules => AppearanceRules(
    _profile,
    _ready ? host.snapshot.typography : TypographyCapabilities.none,
  );

  Future<void> _appearanceTail = Future.value();
  final _appearanceResults = <int, Completer<void>>{};
  int _appearanceRevision = 0, _appearanceRequest = 0;
  int _defaultsRevision = 0;
  bool _appearanceNeedsReconcile = false;
  ({String session, String id, Map<String, dynamic> value})? _appearanceIntent;

  void invalidate() {
    _appearanceRevision++;
    _appearanceIntent = null;
    for (final pending in _appearanceResults.values) {
      if (!pending.isCompleted) pending.complete();
    }
    _appearanceResults.clear();
  }

  Future<Map<String, dynamic>> resolve(
    Map<String, dynamic> value, {
    TypographyCapabilities? capabilities,
  }) async {
    final diagnose =
        const bool.fromEnvironment('BUSYBOOKS_READER_DIAGNOSTICS') ||
        Platform.environment['BUSYBOOKS_READER_DIAGNOSTICS'] == '1';
    final mode = diagnose
        ? ref.read(appSettingsControllerProvider).themeMode.name
        : null;
    final choice = FontChoice.parse(value['font']) ?? FontChoice.serif;
    final resolved =
        Platform.isIOS ||
            value['publisher'] == true ||
            capabilities?.fontFamily == false
        ? null
        : await ref.read(readingFontServiceProvider).resolve(choice);
    final effective = {
      ...value,
      'systemDark': dark() == true,
      if (resolved != null) 'resolvedFont': resolved.toJson(),
    };
    if (capabilities != null) {
      if (!capabilities.fontFamily) {
        effective.remove('font');
        effective.remove('resolvedFont');
      }
      if (!capabilities.fontFamily && !capabilities.textMetrics) {
        effective.remove('publisher');
      }
      if (!capabilities.textMetrics) {
        for (final key in AppearanceRules.metricFields) {
          effective.remove(key);
        }
      }
    }
    if (diagnose) {
      debugPrint(
        'reader-theme applicationTheme=$mode '
        'resolvedBrightness=${dark() == true ? 'dark' : 'light'} '
        'chromeDark=${dark()} color=${effective['color']} '
        'systemDark=${effective['systemDark']}',
      );
    }
    return effective;
  }

  Future<void> setAppearance(
    Map<String, dynamic> changes, {
    bool defaults = false,
  }) {
    if (!_ready) {
      return Future.error(StateError(failure()));
    }
    if (!rules.permits(changes.keys)) {
      return Future.error(StateError(failure()));
    }
    if (changes.containsKey('font') &&
        FontChoice.parse(changes['font']) == null) {
      return Future.error(const FormatException('Invalid font family'));
    }
    final session = host.sessionId, id = host.snapshot.bookId!;
    final pending = _appearanceIntent;
    final base = pending?.session == session && pending?.id == id
        ? pending!.value
        : value;
    final next = _profile.normalize({...base, ...changes});
    return _queueAppearance(session, id, next, defaults: defaults);
  }

  Future<void> resetAppearance() {
    if (!_ready) {
      return Future.error(StateError(failure()));
    }
    final value = ref
        .read(appSettingsControllerProvider)
        .appearanceFor(_profile);
    return _queueAppearance(
      host.sessionId,
      host.snapshot.bookId!,
      value,
      reset: true,
    );
  }

  Future<void> retry(ReaderFailure failure) {
    final change = failure.change;
    if (failure.session != host.sessionId || change == null || !_ready) {
      return Future.value();
    }
    if (change.reset) return resetAppearance();
    return _queueAppearance(
      host.sessionId,
      host.snapshot.bookId!,
      change.value,
      defaults: failure.operation == ReaderOperation.defaults,
    );
  }

  Future<void> _queueAppearance(
    String session,
    String id,
    Map<String, dynamic> next, {
    bool defaults = false,
    bool reset = false,
  }) {
    final revision = defaults ? ++_defaultsRevision : ++_appearanceRevision;
    final action = defaults
        ? ReaderOperation.defaults
        : ReaderOperation.appearance;
    // A new edit supersedes the previous retry immediately, even while its
    // database write is still waiting behind a renderer acknowledgement.
    onResult(action, null);
    bool current() =>
        host.mounted &&
        session == host.sessionId &&
        id == host.snapshot.bookId &&
        revision == (defaults ? _defaultsRevision : _appearanceRevision);
    final profile = _profile;
    if (!defaults) {
      _appearanceIntent = (session: session, id: id, value: next);
      // Release superseded renderer waiters. The adapter independently cancels
      // their restoration, and late replies no longer own a preference write.
      for (final pending in _appearanceResults.values) {
        if (!pending.isCompleted) pending.complete();
      }
      if (host.snapshot.ready) {
        unawaited(
          host.send('cancelAppearance').catchError((Object error) {
            if (current()) onResult(ReaderOperation.controls, error);
          }),
        );
      }
    }
    final operation = _appearanceTail.then((_) async {
      bool owned() =>
          host.mounted &&
          session == host.sessionId &&
          id == host.snapshot.bookId;
      if (!owned() || (!defaults && revision != _appearanceRevision)) return;
      if (defaults) {
        await ref
            .read(appSettingsControllerProvider.notifier)
            .updateReadingDefaults(profile, next);
        return;
      }
      final previous = value;
      final render = canRender();
      if (!render) _appearanceNeedsReconcile = true;
      try {
        if (render) {
          await _renderAppearance(next, revision, session);
          if (!owned() || revision != _appearanceRevision) return;
        }
        await ref
            .read(workspaceControllerProvider.notifier)
            .updateBook(id, BookAppearance(reset ? null : next));
      } catch (error, trace) {
        if (render &&
            owned() &&
            revision == _appearanceRevision &&
            host.snapshot.ready &&
            !host.suspended &&
            canRender()) {
          try {
            await _renderAppearance(previous, revision, session);
          } catch (restoreError) {
            if (current()) {
              _appearanceNeedsReconcile = true;
              onResult(ReaderOperation.reconcile, restoreError);
            }
          }
        }
        Error.throwWithStackTrace(error, trace);
      }
    });
    _appearanceTail = operation
        .then<void>(
          (_) {
            if (!current()) return;
            onResult(action, null);
            if (!defaults && canRender()) {
              _appearanceNeedsReconcile = false;
              onResult(ReaderOperation.reconcile, null);
            }
          },
          onError: (Object error) {
            if (current()) {
              onResult(
                action,
                error,
                change: AppearanceChange(next, reset: reset),
              );
            }
          },
        )
        .whenComplete(() {
          if (!defaults && revision == _appearanceRevision) {
            _appearanceIntent = null;
          }
        });
    return operation;
  }

  Future<void> _renderAppearance(
    Map<String, dynamic> value,
    int revision,
    String session,
  ) async {
    final resolved = await resolve(value, capabilities: rules.typography);
    if (!host.mounted ||
        session != host.sessionId ||
        revision != _appearanceRevision ||
        host.suspended ||
        !canRender()) {
      _appearanceNeedsReconcile = true;
      return;
    }
    final request = ++_appearanceRequest, result = Completer<void>();
    _appearanceResults[request] = result;
    try {
      await Future.wait<void>([
        result.future.timeout(const Duration(seconds: 15)),
        host.send('appearance', {'value': resolved, 'request': request}),
      ], eagerError: true);
    } finally {
      _appearanceResults.remove(request);
    }
  }

  Future<bool> reconcile(bool Function() current) async {
    if (!_appearanceNeedsReconcile || !host.snapshot.ready || host.suspended) {
      return true;
    }
    final session = host.sessionId, id = host.snapshot.bookId;
    await _appearanceTail;
    if (!current() || !host.snapshot.ready || host.suspended) return false;
    final revision = _appearanceRevision;
    try {
      await _renderAppearance(value, revision, session);
    } catch (error) {
      if (current() && revision == _appearanceRevision) {
        onResult(ReaderOperation.reconcile, error);
      }
      return false;
    }
    if (current() &&
        id == host.snapshot.bookId &&
        revision == _appearanceRevision) {
      _appearanceNeedsReconcile = false;
      onResult(ReaderOperation.reconcile, null);
    }
    return current();
  }
}
