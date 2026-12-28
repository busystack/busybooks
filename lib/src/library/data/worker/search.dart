part of '../library_store.dart';

final class SearchRecords extends StoreRequest<SavedSearchPage> {
  const SearchRecords(this.search, {this.limit = 100, this.token, this.cursor})
    : super('searchRecords');
  final SavedSearch search;
  final int limit;
  final String? token;
  final SearchCursor? cursor;
  @override
  Future<SavedSearchPage> _run(_StoreSession store) =>
      store.search.searchRecords(this);
}

final class ValidateSearchResult extends StoreRequest<bool> {
  const ValidateSearchResult(
    this.search,
    this.bookId, {
    this.annotationId,
    required this.sourceDigest,
  }) : super('validateSearchResult');
  final SavedSearch search;
  final String bookId;
  final String? annotationId, sourceDigest;
  @override
  bool _run(_StoreSession store) => store.search.validateSearchResult(this);
}

final class _RecordSearch {
  _RecordSearch(this.db);
  final _StoreDatabase db;
  Database get database => db.database;
  final cancelledSearches = <String>{};
  final activeSearches = <String>{};
  int searchRestoreEpoch = 0;
  int searchRevision = 0;
  void checkSearchScope(SavedSearch args) {
    if (!const {
      BookSearchCategory.books,
      BookSearchCategory.annotations,
      BookSearchCategory.bookmarks,
    }.contains(args.category)) {
      throw const FormatException('Unknown reading-data search category');
    }
    if (args.scope.kind != BookSearchScopeKind.allSavedBooks &&
        args.scope.id == null) {
      throw const FormatException('Missing search scope ID');
    }
    final collection = args.collectionId;
    if (collection != null &&
        database.select('SELECT id FROM collections WHERE id=?', [
          collection,
        ]).isEmpty) {
      throw const WorkspaceException(
        FailureKind.searchUnavailable,
        '',
        'The search collection no longer exists.',
      );
    }
    if (args.bookId != null &&
        database.select("SELECT 1 FROM records WHERE id=? AND kind='book'", [
          args.bookId,
        ]).isEmpty) {
      throw const WorkspaceException(
        FailureKind.searchUnavailable,
        '',
        'The search book no longer exists.',
      );
    }
  }

  bool searchIncludesBook(String id, SavedSearch args) {
    if (args.bookId != null && args.bookId != id) return false;
    final collection = args.collectionId;
    return collection == null ||
        database.select(
          'SELECT 1 FROM memberships WHERE collection_id=? AND book_id=?',
          [collection, id],
        ).isNotEmpty;
  }

  Map<String, SearchDraft> searchDrafts(SavedSearch search) => {
    for (final draft in search.drafts) draft.source.id: draft,
  };

  // A search page needs matching fields and paths, never the cover or
  // publication tree. A matched book is hydrated at most once per page.
  Map<String, Map<String, dynamic>> _searchOwners(Iterable<String> ids) {
    final keys = ids.toSet().toList();
    if (keys.isEmpty) return {};
    final parameters = _placeholders(keys.length);
    final rows = database.select("""
      SELECT id, json_remove(json, '\$.cover','\$.outline','\$.pageLabels',
                            '\$.appearance','\$.anchor') AS summary
      FROM records WHERE kind='book' AND id IN ($parameters)
    """, keys);
    final owners = <String, Map<String, dynamic>>{
      for (final row in rows)
        row['id'] as String: {
          ...jsonDecode(row['summary'] as String) as Map<String, dynamic>,
          'locations': <String>[],
        },
    };
    for (final row in database.select('''
        SELECT book_id,path FROM locations WHERE book_id IN ($parameters)
        ORDER BY book_id,preferred DESC,verified DESC,path
    ''', keys)) {
      (owners[row['book_id']]?['locations'] as List<String>?)?.add(
        row['path'] as String,
      );
    }
    return owners;
  }

  SearchRange? _annotationMatch(ReadingSearchMatcher matcher, Map annotation) =>
      matcher.first({
        for (final key in ['text', 'note', 'reference'])
          key: annotation[key] as String? ?? '',
      });

  SavedMatch? makeSearchResult(
    Map<String, dynamic> owner,
    Map<String, dynamic>? annotation,
    ReadingSearchMatcher matcher, {
    SearchRange? annotationMatch,
  }) {
    final paths = owner['locations'] as List<String>;
    final bookFields = <String, String>{
      for (final key in ['title', 'author', 'series'])
        key: owner[key] as String? ?? '',
    };
    var match = annotation == null
        ? matcher.first(bookFields)
        : annotationMatch ?? _annotationMatch(matcher, annotation);
    String? matchedText = match == null
        ? null
        : (annotation ?? bookFields)[match.field] as String?;
    if (annotation == null && match == null) {
      // Match each actual location separately: a synthetic join must not
      // create phrases spanning two unrelated filesystem references.
      for (final path in {
        ...paths,
        ...((owner['paths'] as List?)?.cast<String>() ?? const <String>[]),
        owner['referencePath'] as String? ?? '',
      }) {
        match = matcher.first({'path': path});
        if (match != null) {
          matchedText = path;
          break;
        }
      }
    }
    if (match == null) return null;
    final excerpt = readingSearchExcerpt(matchedText!, match);
    final annotationSummary = annotation == null
        ? null
        : <String, dynamic>{
            ...annotation,
            for (final key in ['text', 'note', 'reference'])
              key: match.field == key
                  ? excerpt.text
                  : readingSearchSummary(annotation[key] as String? ?? ''),
          };
    return SavedMatch(
      book: Book({
        // Search retains lightweight owner metadata, never cached outlines or
        // full publication state for every result in the saved library.
        for (final key in ['id', 'format', 'originalSuffix', 'state'])
          if (owner[key] != null) key: owner[key],
        for (final key in ['title', 'author', 'series'])
          key: readingSearchSummary(owner[key] as String? ?? '', limit: 500),
        'path': paths.firstOrNull ?? '',
        'referencePath': owner['referencePath'] ?? paths.firstOrNull ?? '',
        'status': 'unverified',
      }),
      annotation: annotationSummary == null
          ? null
          : ReadingAnnotation(annotationSummary),
      match: excerpt,
      sourceDigest: sha256
          .convert(
            utf8.encode(
              jsonEncode({
                // Restoring equal bytes is still a new source generation;
                // an activation captured before restore must be retried.
                'restoreEpoch': searchRestoreEpoch,
                'book': {
                  'id': owner['id'],
                  ...bookFields,
                  // Opening a fallback copy promotes it to preferred. The
                  // search sources are unchanged when only their order changes.
                  'paths': [...paths]..sort(),
                  'references': owner['paths'],
                  'referencePath': owner['referencePath'],
                },
                if (annotation != null) 'annotation': annotation,
              }),
            ),
          )
          .toString(),
    );
  }

  /// Keyset pages bound both SQLite decoding and transport to Flutter. No
  /// publication is opened, prepared, inspected or entered into Recent here.
  /// The cursor is invalidated by any intervening database write; the caller
  /// refreshes from the start instead of reviving a removed membership/record.
  Future<SavedSearchPage> searchRecords(SearchRecords request) async {
    final args = request.search;
    final token = request.token;
    try {
      final query = args.query;
      if (query.isEmpty) {
        return (
          results: const <SavedMatch>[],
          cursor: null,
          hasMore: false,
          scanned: 0,
          sourceRevision: searchRevision,
        );
      }
      checkSearchScope(args);
      final contextDigest = sha256
          .convert(utf8.encode(jsonEncode(args.toJson())))
          .toString();
      final cursor = request.cursor;
      if (cursor != null &&
          (cursor.revision != searchRevision ||
              cursor.restoreEpoch != searchRestoreEpoch ||
              cursor.context != contextDigest)) {
        throw const WorkspaceException(
          FailureKind.searchStale,
          '',
          'Reading data changed. Search again.',
        );
      }
      if (token != null && cancelledSearches.contains(token)) {
        throw const WorkspaceException(
          FailureKind.searchCancelled,
          '',
          'Search cancelled.',
        );
      }
      final limit = request.limit.clamp(1, 200);
      final matcher = ReadingSearchMatcher(query), drafts = searchDrafts(args);
      final results = <SavedMatch>[];
      var row = cursor?.row ?? 0;
      var draftIndex = cursor?.draft ?? 0;
      var rowsDone = cursor?.rowsDone == true;
      var scanned = 0;
      final kind = args.category == BookSearchCategory.books
          ? 'book'
          : 'annotation';
      final scopeClause = args.bookId != null
          ? ' AND ${kind == 'book' ? 'r.id' : 'r.book_id'}=?'
          : args.collectionId != null
          ? ' AND EXISTS(SELECT 1 FROM memberships m WHERE m.collection_id=? AND m.book_id=${kind == 'book' ? 'r.id' : 'r.book_id'})'
          : '';
      final creating = kind == 'book'
          ? const <SearchDraft>[]
          : drafts.values.where((d) => d.creating).toList();
      final owners = <String, Map<String, dynamic>>{};
      final pending = <({Map<String, dynamic> value, SearchRange match})>[];
      var pendingSize = 0;
      void flushMatches() {
        if (pending.isEmpty) return;
        owners.addAll(
          _searchOwners(
            pending
                .map((item) => item.value['bookId'] as String)
                .where((id) => !owners.containsKey(id)),
          ),
        );
        for (final item in pending) {
          final owner = owners[item.value['bookId']];
          if (owner != null) {
            results.add(
              makeSearchResult(
                owner,
                item.value,
                matcher,
                annotationMatch: item.match,
              )!,
            );
          }
        }
        pending.clear();
        pendingSize = 0;
      }

      void matchAnnotation(Map<String, dynamic> value) {
        if (args.category == BookSearchCategory.bookmarks &&
            value['annotationKind'] != 'bookmark') {
          return;
        }
        final overlay = drafts[value['id']];
        // A draft may replace the note, never the persisted owner or locator.
        if (overlay != null && overlay.source.bookId == value['bookId']) {
          value = {...value, 'note': overlay.note};
        }
        final match = _annotationMatch(matcher, value);
        if (match == null) return;
        pending.add((value: value, match: match));
        pendingSize +=
            (value['note'] as String? ?? '').length +
            (value['text'] as String? ?? '').length;
        // Keep batches small even for million-character notes.
        if (pending.length >= 32 ||
            pendingSize >= 1024 * 1024 ||
            results.length + pending.length >= limit) {
          flushMatches();
        }
      }

      if (!rowsDone) {
        final books = kind == 'book';
        final queryRows = database.prepare(
          "SELECT r.rowid,r.id${books ? '' : ',r.json'} FROM records r WHERE r.kind=? AND r.rowid>?$scopeClause ORDER BY r.rowid LIMIT 257",
        );
        try {
          final cursor = queryRows.selectCursor([
            kind,
            row,
            if (args.bookId != null)
              args.bookId
            else if (args.collectionId != null)
              args.collectionId,
          ]);
          // Use one cursor, with lookahead only for keys on book searches.
          final batch = <Row>[];
          while (scanned < 256 && results.length < limit) {
            if (books && batch.isEmpty) {
              while (batch.length < 32 && cursor.moveNext()) {
                batch.add(cursor.current);
              }
              if (batch.isEmpty) break;
              owners.addAll(_searchOwners(batch.map((r) => r['id'] as String)));
            }
            if (!books && !cursor.moveNext()) break;
            final stored = books ? batch.removeAt(0) : cursor.current;
            row = stored['rowid'] as int;
            scanned++;
            if (books) {
              final result = makeSearchResult(
                owners[stored['id']]!,
                null,
                matcher,
              );
              if (result != null) results.add(result);
            } else {
              matchAnnotation(
                jsonDecode(stored['json'] as String) as Map<String, dynamic>,
              );
            }
            if (scanned % 32 == 0) {
              await Future<void>.delayed(Duration.zero);
              if (token != null && cancelledSearches.contains(token)) {
                throw const WorkspaceException(
                  FailureKind.searchCancelled,
                  '',
                  'Search cancelled.',
                );
              }
            }
          }
          flushMatches();
          rowsDone = batch.isEmpty && !cursor.moveNext();
        } finally {
          queryRows.close();
        }
      }
      while (rowsDone &&
          draftIndex < creating.length &&
          scanned < 256 &&
          results.length < limit) {
        final draft = creating[draftIndex++];
        final value = draft.source.toJson();
        scanned++;
        // A failed creation is visible, while a deleted saved annotation is
        // never reintroduced by an ordinary edit draft.
        if (db.annotation(draft.source.id) != null ||
            !searchIncludesBook(value['bookId'] as String, args) ||
            args.category == BookSearchCategory.bookmarks &&
                value['annotationKind'] != 'bookmark') {
          continue;
        }
        matchAnnotation(value);
      }
      flushMatches();
      return (
        results: List<SavedMatch>.unmodifiable(results),
        hasMore: !rowsDone || draftIndex < creating.length,
        cursor: SearchCursor(
          row: row,
          draft: draftIndex,
          rowsDone: rowsDone,
          revision: searchRevision,
          restoreEpoch: searchRestoreEpoch,
          context: contextDigest,
        ),
        scanned: scanned,
        sourceRevision: searchRevision,
      );
    } finally {
      if (token != null) {
        activeSearches.remove(token);
        cancelledSearches.remove(token);
      }
    }
  }

  bool validateSearchResult(ValidateSearchResult request) {
    final args = request.search;
    checkSearchScope(args);
    final target = request.bookId;
    final owner = _searchOwners([target])[target];
    if (owner == null || !searchIncludesBook(owner['id'] as String, args)) {
      return false;
    }
    Map<String, dynamic>? annotation;
    if (args.category != BookSearchCategory.books) {
      final id =
          request.annotationId ??
          (throw const FormatException('Missing annotation ID'));
      annotation = db.annotation(id);
      final overlay = searchDrafts(args)[id];
      if (annotation == null && overlay?.creating == true) {
        annotation = overlay!.source.toJson();
      }
      if (annotation == null ||
          annotation['bookId'] != owner['id'] ||
          args.category == BookSearchCategory.bookmarks &&
              annotation['annotationKind'] != 'bookmark') {
        return false;
      }
      if (overlay != null && overlay.source.bookId == owner['id']) {
        annotation = {...annotation, 'note': overlay.note};
      }
    }
    final result = makeSearchResult(
      owner,
      annotation,
      ReadingSearchMatcher(args.query),
    );
    return result != null && result.sourceDigest == request.sourceDigest;
  }
}
