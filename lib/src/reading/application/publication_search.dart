import 'dart:async';
import 'dart:math';

import '../../library/domain/immutable_json.dart';

enum SearchPhase { idle, searching, done, error, cancelled }

final class PublicationSearchState {
  const PublicationSearchState({
    this.query = '',
    this.phase = SearchPhase.idle,
    this.matches = const [],
    this.progress = 0,
    this.current = -1,
    this.total = 0,
    this.offset = 0,
    this.limit = 200,
  });

  final String query;
  final SearchPhase phase;
  final List<Map<String, dynamic>> matches;
  final int current, total, offset, limit;
  final double progress;
  bool get searching => phase == SearchPhase.searching;

  PublicationSearchState copy({
    SearchPhase? phase,
    List<Map<String, dynamic>>? matches,
    double? progress,
    int? current,
    int? total,
    int? offset,
    int? limit,
  }) => PublicationSearchState(
    query: query,
    phase: phase ?? this.phase,
    matches: matches == null ? this.matches : List.unmodifiable(matches),
    progress: progress ?? this.progress,
    current: current ?? this.current,
    total: total ?? this.total,
    offset: offset ?? this.offset,
    limit: limit ?? this.limit,
  );
}

/// Owns a single native query. All waiters share its completion and a stale
/// command failure or timeout cannot complete its replacement.
final class PublicationSearch {
  PublicationSearch({
    required this.send,
    required this.session,
    required this.canSearch,
    required this.read,
    required this.publish,
    this.timeout = const Duration(seconds: 60),
  });

  final Future<void> Function(String, Map<String, dynamic>) send;
  final String Function() session;
  final bool Function() canSearch;
  final PublicationSearchState Function() read;
  final void Function(PublicationSearchState) publish;
  final Duration timeout;
  int _revision = 0;
  int get revision => _revision;
  Timer? _timer;
  Completer<bool>? _completion;
  String? _owner;

  static bool handles(Object? type) => const {
    'match',
    'matches',
    'searchStart',
    'searchProgress',
    'searchDone',
    'searchError',
  }.contains(type);

  void _finish(bool success) {
    _timer?.cancel();
    _timer = null;
    _completion?.complete(success);
    _completion = null;
  }

  void invalidate() {
    ++_revision;
    _owner = null;
    _finish(false);
  }

  bool _owns(int id) => id == _revision && _owner == session();

  void _fail(int id) {
    if (id != _revision || _completion == null) return;
    _finish(false);
    if (_owns(id)) publish(read().copy(phase: SearchPhase.error));
  }

  void _watch(int id) {
    _timer?.cancel();
    _timer = Timer(timeout, () => _fail(id));
  }

  void start(String query, {int offset = 0, int limit = 200}) {
    if (!canSearch()) return;
    invalidate();
    _owner = session();
    final id = _revision;
    final next = PublicationSearchState(
      query: query,
      phase: query.isEmpty ? SearchPhase.idle : SearchPhase.searching,
      offset: max(0, offset),
      limit: limit.clamp(1, 500),
    );
    if (next.searching) {
      _completion = Completer<bool>();
      _watch(id);
    }
    publish(next);
    if (_owns(id)) unawaited(_submit(id, next));
  }

  Future<void> _submit(int id, PublicationSearchState request) async {
    try {
      // Submit both commands before yielding so later work cannot interleave.
      await Future.wait<void>([
        send('cancelSearch', {'queryId': id}),
        if (request.searching)
          send('search', {
            'query': request.query,
            'queryId': id,
            'offset': request.offset,
            'limit': request.limit,
          }),
      ], eagerError: true);
    } catch (_) {
      _fail(id);
    }
  }

  bool accept(Map<String, dynamic> event) {
    if (_completion == null ||
        _owner != session() ||
        event['session'] != _owner ||
        event['queryId'] != _revision) {
      return false;
    }
    final state = read();
    final next = switch (event['type']) {
      'matches' => state.copy(
        matches: [
          ...state.matches,
          ...(event['items'] as List).cast<Map>().map(immutableJson),
        ],
      ),
      'match' => state.copy(matches: [...state.matches, immutableJson(event)]),
      'searchStart' => state.copy(
        matches: [],
        progress: 0,
        total: 0,
        offset: event['offset'] as int?,
        limit: event['limit'] as int?,
      ),
      'searchProgress' => state.copy(
        progress: (event['progress'] as num).toDouble(),
      ),
      'searchDone' => state.copy(
        progress: 1,
        phase: SearchPhase.done,
        total: event['total'] as int? ?? state.matches.length,
      ),
      'searchError' => state.copy(phase: SearchPhase.error),
      _ => null,
    };
    if (next == null) return false;
    if (next.searching) {
      _watch(_revision);
    } else {
      _finish(next.phase == SearchPhase.done);
    }
    publish(next);
    return true;
  }

  Future<bool> wait() async {
    final id = _revision, completion = _completion;
    if (completion != null && !await completion.future) return false;
    return _owns(id) && read().phase == SearchPhase.done;
  }

  Future<bool> loadWindow(int index) async {
    final state = read();
    if (!canSearch() || index < 0 || state.query.isEmpty) return false;
    if (index >= state.offset && index < state.offset + state.matches.length) {
      return true;
    }
    start(
      state.query,
      offset: index ~/ state.limit * state.limit,
      limit: state.limit,
    );
    if (!await wait()) return false;
    final result = read();
    return result.query == state.query &&
        index >= result.offset &&
        index < result.offset + result.matches.length;
  }

  Future<void> cancel({required bool ready}) async {
    invalidate();
    final id = _revision, owner = session();
    try {
      if (ready) await send('cancelSearch', {'queryId': id});
    } catch (_) {
      // Advancing the revision already rejects any pending results.
    }
    if (id != _revision || owner != session()) return;
    final state = read();
    publish(
      state.copy(
        phase: state.query.isEmpty ? SearchPhase.idle : SearchPhase.cancelled,
      ),
    );
  }
}
