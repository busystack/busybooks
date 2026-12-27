import 'dart:async';

import '../../library/domain/book.dart';

/// Debounces location changes by book. Explicit flush joins any in-flight
/// autosave and includes locations received while that write was in progress.
final class ReadingPositionWriter {
  ReadingPositionWriter({
    required this.save,
    required this.onResult,
    this.delay = const Duration(milliseconds: 350),
  });

  final Future<void> Function(String, ReadingPosition) save;
  final void Function(String bookId, Object? error) onResult;
  final Duration delay;
  final _pending = <String, ReadingPosition>{};
  Timer? _timer;
  Future<void>? _writing;
  bool _disposed = false;

  void record(String id, ReadingPosition position) {
    _pending[id] = position;
    _timer?.cancel();
    _timer = Timer(delay, () {
      // Failed autosaves remain pending. A later explicit flush reports errors.
      unawaited(flush().catchError((Object _) {}));
    });
  }

  Future<void> flush() async {
    _timer?.cancel();
    while (!_disposed && (_writing != null || _pending.isNotEmpty)) {
      await (_writing ??= _saveNext().whenComplete(() => _writing = null));
    }
  }

  Future<void> _saveNext() async {
    final id = _pending.keys.first;
    final position = _pending[id]!;
    try {
      await save(id, position);
      if (identical(position, _pending[id])) _pending.remove(id);
      if (!_disposed && !_pending.containsKey(id)) onResult(id, null);
    } catch (error) {
      if (!_disposed) onResult(id, error);
      rethrow;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
