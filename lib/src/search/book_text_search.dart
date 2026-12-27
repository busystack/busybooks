import 'dart:async';

import '../reading/application/reader_controller.dart';
import 'book_search_state.dart';

/// Binds the search window's generation to the reader's native query. Paging
/// may change the query revision without changing the search window owner.
final class BookTextSearch {
  ({String session, int revision, int generation})? _nativeRequest;
  Completer<void>? _nativeDone;

  int _windowRequests = 0;
  bool get _windowLoading => _windowRequests > 0;

  Future<void> start(ReaderController reader, BookSearchState state) {
    _finishNative();
    final done = _nativeDone = Completer<void>();
    _nativeRequest = (
      session: reader.sessionId,
      revision: reader.searchRevision + 1,
      generation: state.generation,
    );
    reader.search(state.query);
    return done.future;
  }

  void clear() {
    _nativeRequest = null;
    _finishNative();
  }

  void cancel(ReaderController reader, String? bookId) {
    final request = _nativeRequest;
    clear();
    if (request != null &&
        reader.stateBookId == bookId &&
        reader.sessionId == request.session) {
      unawaited(reader.cancelSearch());
    }
  }

  void _finishNative() {
    final done = _nativeDone;
    _nativeDone = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  Future<bool> loadWindow(ReaderController reader, int index) async {
    _windowRequests++;
    try {
      return await reader.loadSearchWindow(index);
    } finally {
      _windowRequests--;
    }
  }

  BookSearchState? receive({
    required BookSearchState state,
    required ReaderState next,
    required ReaderController reader,
    required String? identity,
    required void Function() refresh,
  }) {
    var request = _nativeRequest;
    if (_windowLoading &&
        request != null &&
        request.session == reader.sessionId &&
        next.query == state.query) {
      request = (
        session: request.session,
        revision: reader.searchRevision,
        generation: request.generation,
      );
      _nativeRequest = request;
    }
    if (request != null &&
        request.session == reader.sessionId &&
        request.revision == reader.searchRevision &&
        request.generation == state.generation &&
        next.bookId == state.bookId &&
        next.query == state.query) {
      final results = [
        for (final match in next.matches)
          if (match['anchor'] is Map)
            BookTextSearchResult(next.bookId!, request.session, match),
      ];
      final updated = state.copy(
        results: List.unmodifiable(results),
        selected: searchSelectionIndex(results, identity),
        loading: next.searching,
        progress: next.searchProgress,
        error: next.search.phase == SearchPhase.error ? 'text-search' : null,
        clearError: next.search.phase != SearchPhase.error,
        unavailable: next.search.phase == SearchPhase.cancelled
            ? 'search-cancelled'
            : null,
        clearUnavailable: next.search.phase != SearchPhase.cancelled,
        rendererSession: request.session,
        totalOccurrences: next.search.phase == SearchPhase.done
            ? next.searchTotal
            : null,
        clearOccurrences:
            next.search.phase != SearchPhase.done && !next.searching,
        resultOffset: next.searchOffset,
        hasMore:
            next.search.phase == SearchPhase.done &&
            next.searchOffset + results.length < next.searchTotal,
      );
      if (!next.searching) _finishNative();
      return updated;
    } else if (request != null &&
        request.session == reader.sessionId &&
        next.bookId == state.bookId &&
        next.search.phase == SearchPhase.cancelled) {
      _nativeRequest = null;
      _finishNative();
      return state.copy(
        loading: false,
        results: const [],
        selected: -1,
        hasMore: false,
        unavailable: 'search-cancelled',
        clearOccurrences: true,
      );
    } else if (request != null &&
        (request.session != reader.sessionId || next.bookId != state.bookId)) {
      refresh();
    }
    return null;
  }
}
