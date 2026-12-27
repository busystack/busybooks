import 'dart:convert';

import '../app/command_registry.dart';
import '../book_workspace/application/book_sidebar_controller.dart';
import '../library/domain/book.dart';
import '../reading/domain/publication_outline.dart';
import '../workspace/workspace_model.dart';
import 'book_search_repository.dart';

const searchCategoryCommands = {
  BusyBooksCommandIds.searchBookText: BookSearchCategory.bookText,
  BusyBooksCommandIds.searchAnnotations: BookSearchCategory.annotations,
  BusyBooksCommandIds.searchBookmarks: BookSearchCategory.bookmarks,
  BusyBooksCommandIds.searchChapters: BookSearchCategory.chapters,
  BusyBooksCommandIds.searchBooks: BookSearchCategory.books,
  BusyBooksCommandIds.searchRecent: BookSearchCategory.recent,
  BusyBooksCommandIds.commandPalette: BookSearchCategory.actions,
};

sealed class BookSearchResult {
  const BookSearchResult();
  String get identity;
}

final class BookTextSearchResult extends BookSearchResult {
  const BookTextSearchResult(this.bookId, this.session, this.match);
  final String bookId, session;
  final Map<String, dynamic> match;
  Map<String, dynamic> get anchor =>
      (match['anchor'] as Map).cast<String, dynamic>();
  @override
  String get identity => '$bookId:$session:${jsonEncode(match['anchor'])}';
}

final class AnnotationSearchResult extends BookSearchResult {
  const AnnotationSearchResult(
    this.annotation,
    this.note, {
    this.book,
    this.sourceDigest,
  });
  final ReadingAnnotation annotation;
  final String note;
  final Book? book;
  final String? sourceDigest;
  @override
  String get identity => '${annotation.bookId}:${annotation.id}';
}

final class ChapterSearchResult extends BookSearchResult {
  const ChapterSearchResult(
    this.bookId,
    this.chapter, {
    this.ancestors = const [],
  });
  final String bookId;
  final PublicationOutlineNode chapter;
  final List<String> ancestors;
  @override
  String get identity => '$bookId:${chapter.id}';
}

final class BookMetadataSearchResult extends BookSearchResult {
  const BookMetadataSearchResult(this.book, {this.sourceDigest, this.excerpt});
  final Book book;
  final String? sourceDigest;
  final String? excerpt;
  @override
  String get identity => book.id;
}

final class RecentBookSearchResult extends BookSearchResult {
  const RecentBookSearchResult(this.resource, {required this.title});
  final RecentResource resource;
  final String title;
  @override
  String get identity => '${resource.kind}:${resource.resourceId}';
}

final class BookActionSearchResult extends BookSearchResult {
  const BookActionSearchResult(
    this.command,
    this.title, {
    this.category = '',
    this.description,
    this.disabledReason,
    this.enabled,
  });
  final BusyBooksCommand command;
  final String title, category;
  final String? description, disabledReason;
  final bool? enabled;
  bool get available => enabled ?? command.canExecute;
  @override
  String get identity => command.id;
}

class BookSearchState {
  const BookSearchState({
    this.active = false,
    this.category = BookSearchCategory.books,
    this.scope = const BookSearchScope.all(),
    this.bookId,
    this.originRoute,
    this.query = '',
    this.results = const [],
    this.selected = -1,
    this.focusRequest = 0,
    this.generation = 0,
    this.loading = false,
    this.error,
    this.previousPanel,
    this.previousOpen = false,
    this.rendererSession,
    this.progress,
    this.hasMore = false,
    this.resultOffset = 0,
    this.totalOccurrences,
    this.activeOccurrence,
    this.unavailable,
    this.sourceRevision,
  });
  final bool active, loading, previousOpen, hasMore;
  final BookSearchCategory category;
  final BookSearchScope scope;
  final String? bookId, originRoute;
  final String query;
  final List<BookSearchResult> results;
  final int selected, focusRequest, generation, resultOffset;
  final int? totalOccurrences, activeOccurrence, sourceRevision;
  final String? error, rendererSession, unavailable;
  final double? progress;
  final BookSidebarPanel? previousPanel;
  bool get waitingForInput =>
      query.isEmpty && category != BookSearchCategory.actions;
  bool get showingInitialList =>
      query.isEmpty && category == BookSearchCategory.actions;
  BookSearchState copy({
    bool? active,
    BookSearchCategory? category,
    BookSearchScope? scope,
    String? bookId,
    bool clearBook = false,
    String? originRoute,
    String? query,
    List<BookSearchResult>? results,
    int? selected,
    int? focusRequest,
    int? generation,
    bool? loading,
    String? error,
    bool clearError = false,
    BookSidebarPanel? previousPanel,
    bool? previousOpen,
    String? rendererSession,
    double? progress,
    bool? hasMore,
    int? resultOffset,
    int? totalOccurrences,
    int? activeOccurrence,
    bool clearOccurrences = false,
    String? unavailable,
    bool clearUnavailable = false,
    int? sourceRevision,
  }) => BookSearchState(
    active: active ?? this.active,
    category: category ?? this.category,
    scope: scope ?? this.scope,
    bookId: clearBook ? null : bookId ?? this.bookId,
    originRoute: originRoute ?? this.originRoute,
    query: query ?? this.query,
    results: results ?? this.results,
    selected: selected ?? this.selected,
    focusRequest: focusRequest ?? this.focusRequest,
    generation: generation ?? this.generation,
    loading: loading ?? this.loading,
    error: clearError ? null : error ?? this.error,
    previousPanel: previousPanel ?? this.previousPanel,
    previousOpen: previousOpen ?? this.previousOpen,
    rendererSession: rendererSession ?? this.rendererSession,
    progress: progress,
    hasMore: hasMore ?? this.hasMore,
    resultOffset: resultOffset ?? this.resultOffset,
    totalOccurrences: clearOccurrences
        ? null
        : totalOccurrences ?? this.totalOccurrences,
    activeOccurrence: clearOccurrences
        ? null
        : activeOccurrence ?? this.activeOccurrence,
    unavailable: clearUnavailable ? null : unavailable ?? this.unavailable,
    sourceRevision: sourceRevision ?? this.sourceRevision,
  );
}

int searchSelectionIndex(List<BookSearchResult> results, String? identity) {
  if (results.isEmpty) return -1;
  // A removed target must never redirect Enter to the replacement row.
  return identity == null
      ? 0
      : results.indexWhere((r) => r.identity == identity);
}
