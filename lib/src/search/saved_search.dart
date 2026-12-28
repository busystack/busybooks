import '../library/data/reading_search.dart';
import '../library/domain/book.dart';

enum BookSearchCategory {
  bookText,
  annotations,
  bookmarks,
  chapters,
  books,
  recent,
  actions,
}

enum BookSearchScopeKind { thisBook, currentCollection, allSavedBooks }

class BookSearchScope {
  const BookSearchScope(this.kind, {this.id, this.name = ''});
  const BookSearchScope.all()
    : kind = BookSearchScopeKind.allSavedBooks,
      id = null,
      name = '';
  final BookSearchScopeKind kind;
  final String? id;
  final String name;
  @override
  bool operator ==(Object other) =>
      other is BookSearchScope &&
      other.kind == kind &&
      other.id == id &&
      other.name == name;
  @override
  int get hashCode => Object.hash(kind, id, name);
}

typedef SearchDraft = ({ReadingAnnotation source, String note, bool creating});

final class SavedSearch {
  SavedSearch(
    this.category,
    this.query,
    this.scope,
    Iterable<SearchDraft> drafts,
  ) : drafts = List.unmodifiable(drafts);

  final BookSearchCategory category;
  final String query;
  final BookSearchScope scope;
  final List<SearchDraft> drafts;

  String? get bookId =>
      scope.kind == BookSearchScopeKind.thisBook ? scope.id : null;
  String? get collectionId =>
      scope.kind == BookSearchScopeKind.currentCollection ? scope.id : null;
  Map<String, dynamic> toJson() => {
    'category': category.name,
    'query': query,
    if (scope.kind == BookSearchScopeKind.thisBook) 'bookId': scope.id,
    if (scope.kind == BookSearchScopeKind.currentCollection)
      'collectionId': scope.id,
    'drafts': [
      for (final draft in drafts)
        {
          // Saved records own the quotation and locator. Only a new draft
          // supplies an entire annotation to the worker.
          'annotation': draft.creating
              ? draft.source.toJson()
              : {'id': draft.source.id, 'bookId': draft.source.bookId},
          'note': draft.note,
          'creating': draft.creating,
        },
    ],
  };
}

/// Only the worker interprets the cursor and its source revision.
final class SearchCursor {
  const SearchCursor({
    required this.row,
    required this.draft,
    required this.rowsDone,
    required this.revision,
    required this.restoreEpoch,
    required this.context,
  });
  final int row, draft, revision, restoreEpoch;
  final bool rowsDone;
  final String context;
}

final class SavedMatch {
  const SavedMatch({
    required this.book,
    required this.sourceDigest,
    required this.match,
    this.annotation,
  });
  final Book book;
  final ReadingAnnotation? annotation;
  final String sourceDigest;
  final SearchExcerpt match;
}

typedef SavedSearchPage = ({
  List<SavedMatch> results,
  SearchCursor? cursor,
  bool hasMore,
  int scanned,
  int sourceRevision,
});
