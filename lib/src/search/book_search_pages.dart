import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../library/data/library_store.dart';
import '../reading/domain/publication_outline.dart';
import '../workspace/workspace_controller.dart';
import 'book_search_repository.dart';
import 'book_search_state.dart';

/// Owns the continuation of a single saved or local search. A cancelled
/// worker reply cannot advance the cursor of its replacement.
final class BookSearchPages {
  static const _batchSize = 100;
  static const _maxResults = 1000;
  int _serial = 0;
  int _localCursor = 0;
  SearchCursor? _cursor;
  String? _token;
  ReadingDataStore? _store;
  StreamSubscription<int>? _changes;

  void cancel() {
    final token = _token;
    _token = null;
    _cursor = null;
    _localCursor = 0;
    if (token != null) {
      unawaited(_store?.cancelRecordSearch(token).catchError((Object _) {}));
    }
  }

  void release() {
    cancel();
    unawaited(_changes?.cancel());
    _changes = null;
    _store = null;
  }

  Future<void> saved({
    required ReadingDataStore store,
    required SavedSearch search,
    required void Function() onChanged,
    required bool Function() isCurrent,
    required BookSearchState Function() read,
    required void Function(BookSearchState) publish,
    required String? selected,
    required bool append,
  }) async {
    _store = store;
    _changes ??= store.changes.listen((_) => onChanged());
    final token = 'window-search:${++_serial}';
    _token = token;
    final results = <BookSearchResult>[if (append) ...read().results];
    var added = 0;
    while (true) {
      final page = await store.searchRecords(
        search,
        requestToken: token,
        limit: _batchSize - added,
        cursor: _cursor,
      );
      if (_token != token || !isCurrent()) return;
      results.addAll(page.results.map(_toResult));
      added += page.results.length;
      _cursor = page.cursor;
      final more = added < _batchSize && page.hasMore && _cursor != null;
      // Preserve completed batches if a later page fails.
      if (page.results.isNotEmpty || !more) {
        publish(
          _window(
            read(),
            results,
            selected,
            loading: more,
            hasMore: page.hasMore,
            revision: page.sourceRevision,
          ),
        );
      }
      if (!more || _token != token || !isCurrent()) return;
    }
  }

  static BookSearchResult _toResult(SavedMatch row) {
    final annotation = row.annotation;
    if (annotation == null) {
      return BookMetadataSearchResult(
        row.book,
        sourceDigest: row.sourceDigest,
        excerpt: row.match.text,
      );
    }
    return AnnotationSearchResult(
      annotation,
      annotation.note,
      book: row.book,
      sourceDigest: row.sourceDigest,
    );
  }

  static BookSearchState _window(
    BookSearchState state,
    List<BookSearchResult> results,
    String? selected, {
    required bool hasMore,
    bool loading = false,
    int? revision,
  }) {
    final removed = results.length > _maxResults
        ? results.length - _maxResults
        : 0;
    if (removed > 0) results.removeRange(0, removed);
    return state.copy(
      results: List.unmodifiable(results),
      selected: searchSelectionIndex(results, selected),
      loading: loading,
      hasMore: hasMore,
      resultOffset: state.resultOffset + removed,
      sourceRevision: revision,
    );
  }

  BookSearchState local(
    BookSearchState state,
    String? selected, {
    required bool append,
    required WorkspaceState workspace,
    required PublicationOutline? outline,
  }) {
    final expression = RegExp(
      RegExp.escape(state.query),
      caseSensitive: false,
      unicode: true,
    );
    final results = <BookSearchResult>[if (append) ...state.results];
    var hasMore = false, added = 0;
    if (state.category == BookSearchCategory.recent) {
      for (final resource in workspace.recent) {
        final title = workspace.recentTitle(resource);
        if (expression.hasMatch('$title\n${resource.path}')) {
          results.add(RecentBookSearchResult(resource, title: title));
        }
      }
    } else if (outline != null && state.bookId != null) {
      for (
        var index = append ? _localCursor : 0;
        index < outline.ordered.length;
        index++
      ) {
        final chapter = outline.ordered[index];
        if (!expression.hasMatch(chapter.title)) continue;
        if (added == _batchSize) {
          hasMore = true;
          _localCursor = index;
          break;
        }

        final ancestors = _ancestors(outline, chapter);
        results.add(
          ChapterSearchResult(state.bookId!, chapter, ancestors: ancestors),
        );
        added++;
      }
    }

    return _window(state, results, selected, hasMore: hasMore);
  }

  static List<String> _ancestors(
    PublicationOutline outline,
    PublicationOutlineNode chapter,
  ) {
    final parents = <String>[];
    var parent = outline.byId[chapter.parentId];
    while (parent != null) {
      parents.add(parent.title);
      parent = outline.byId[parent.parentId];
    }
    return List.unmodifiable(parents.reversed);
  }

  static bool sameChapter(
    ChapterSearchResult result,
    PublicationOutline outline,
  ) {
    final current = outline.byId[result.chapter.id], captured = result.chapter;
    if (current == null ||
        current.title != captured.title ||
        current.depth != captured.depth ||
        current.parentId != captured.parentId ||
        current.pageLabel != captured.pageLabel ||
        jsonEncode(current.destination) != jsonEncode(captured.destination)) {
      return false;
    }

    return listEquals(_ancestors(outline, current), result.ancestors);
  }
}

List<BookActionSearchResult> matchingActions(
  List<BookActionSearchResult> actions,
  String query,
) {
  final categories = actions.map((a) => a.category).toSet().toList();
  int? rank(BookActionSearchResult a) => _commandRank(a, query);
  final results =
      actions.where((a) => a.command.visible() && rank(a) != null).toList()
        ..sort((a, b) {
          final primary = query.isEmpty
              ? categories
                    .indexOf(a.category)
                    .compareTo(categories.indexOf(b.category))
              : rank(a)!.compareTo(rank(b)!);
          if (primary != 0) return primary;
          if (a.available != b.available) return a.available ? -1 : 1;
          final title = a.title.compareTo(b.title);
          return title != 0 ? title : a.identity.compareTo(b.identity);
        });

  return List.unmodifiable(results);
}

int? _commandRank(BookActionSearchResult action, String query) {
  final q = query.toLowerCase(), title = action.title.toLowerCase();
  if (q.isEmpty || title == q) return 0;
  if (title.startsWith(q)) return 1;
  final tokens = q.split(RegExp(r'\s+')),
      words = title.split(RegExp(r'[\s\p{P}]+', unicode: true));
  if (tokens.every((t) => words.any((w) => w.startsWith(t)))) return 2;
  if (title.contains(q)) return 3;
  final metadata =
      '$title ${action.category.toLowerCase()} ${action.description?.toLowerCase() ?? ''}';
  if (tokens.every(metadata.contains)) return 4;
  return action.identity.toLowerCase().contains(q) ? 5 : null;
}
