import 'dart:async';
import 'dart:ui';

import '../../library/domain/book.dart';
import 'reader_state.dart';

/// Read-only session boundary for work that can outlive a renderer or route.
/// Only the reader controller can replace the session or publish reader state.
abstract interface class ReaderSession {
  ReaderState get snapshot;
  String get sessionId;
  int get openingRevision;
  int get presentationId;
  int get focusRevision;
  bool get mounted;
  bool get interactive;
  bool get suspended;
  bool get routeVisible;
  Rect get viewport;
  Future<void> send(String action, [Map<String, dynamic> args = const {}]);
}

Rect? selectionRect(Rect viewport, Object? value) {
  if (value is! Map) return null;
  double? n(String key) {
    final part = value[key];
    return part is num && part.isFinite ? part.toDouble() : null;
  }

  final x = n('x'), y = n('y'), w = n('width'), h = n('height');
  if (x == null || y == null || w == null || h == null || w <= 0 || h <= 0) {
    return null;
  }
  return Rect.fromLTWH(viewport.left + x, viewport.top + y, w, h);
}

abstract interface class ReaderPresentationHost implements ReaderSession {
  Book? get book;
  StreamController<Map<String, dynamic>> get events;
  Future<void> focusChrome();
  Future<void> focusPublication({required bool Function() isCurrent});
  Future<bool?> nativeContentHasFocus();
  Future<void> dismissReaderControls({bool restoreFocus = true});
}
