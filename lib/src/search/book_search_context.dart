import '../workspace/workspace_controller.dart';
import 'book_search_repository.dart';
import 'book_search_state.dart';

/// Search choices for one route and workspace snapshot. Keyboard commands and
/// the search window use the same rules for the initial scope.
final class BookSearchContext {
  const BookSearchContext({
    required this.route,
    required this.bookId,
    required this.workspace,
  });

  final String route;
  final String? bookId;
  final WorkspaceState workspace;

  BookSearchScope get _book => BookSearchScope(
    BookSearchScopeKind.thisBook,
    id: bookId,
    name: workspace.bookById(bookId)?.title ?? '',
  );

  BookSearchScope? get _collection {
    final collection = workspace.workspace;
    if (route == '/' ||
        route == '/settings' ||
        collection == null ||
        collection.isBook) {
      return null;
    }
    return BookSearchScope(
      BookSearchScopeKind.currentCollection,
      id: collection.id,
      name: collection.name,
    );
  }

  List<BookSearchCategory> categories({required bool hasOutline}) {
    if (route == '/settings') return const [BookSearchCategory.actions];
    return [
      if (workspace.bookById(bookId)?.textInteraction == true)
        BookSearchCategory.bookText,
      BookSearchCategory.annotations,
      BookSearchCategory.bookmarks,
      if (bookId != null && hasOutline) BookSearchCategory.chapters,
      BookSearchCategory.books,
      BookSearchCategory.recent,
      BookSearchCategory.actions,
    ];
  }

  BookSearchCategory initialCategory(List<BookSearchCategory> available) {
    if (route == '/settings') return BookSearchCategory.actions;
    if (bookId == null) return BookSearchCategory.books;
    return available.contains(BookSearchCategory.bookText)
        ? BookSearchCategory.bookText
        : BookSearchCategory.annotations;
  }

  List<BookSearchScope> scopes(BookSearchState state) {
    final selected = state.scope;
    final includeBook = state.category != BookSearchCategory.books;
    return [
      if (includeBook && workspace.bookById(bookId) != null) _book,
      if (_collection case final collection?) collection,
      if (selected.kind == BookSearchScopeKind.currentCollection &&
          selected.id != workspace.workspace?.id &&
          workspace.collections.any((c) => c.id == selected.id))
        selected,
      if (includeBook &&
          selected.kind == BookSearchScopeKind.thisBook &&
          selected.id != bookId)
        selected,
      const BookSearchScope.all(),
    ];
  }

  BookSearchScope defaultScope(BookSearchCategory category) {
    if (bookId != null && category != BookSearchCategory.books) return _book;
    return _collection ?? const BookSearchScope.all();
  }

  BookSearchScope resolve(
    BookSearchCategory category,
    BookSearchState state, {
    BookSearchScope? requested,
    BookSearchScope? remembered,
  }) {
    switch (category) {
      case BookSearchCategory.bookText:
      case BookSearchCategory.chapters:
        return _book;
      case BookSearchCategory.actions:
      case BookSearchCategory.recent:
        return const BookSearchScope.all();
      case BookSearchCategory.books:
      case BookSearchCategory.annotations:
      case BookSearchCategory.bookmarks:
        if (requested != null) return requested;
        if (remembered != null && _applies(remembered, category, state)) {
          return remembered;
        }
        return defaultScope(category);
    }
  }

  bool _applies(
    BookSearchScope scope,
    BookSearchCategory category,
    BookSearchState state,
  ) => switch (scope.kind) {
    BookSearchScopeKind.allSavedBooks => true,
    BookSearchScopeKind.thisBook =>
      category != BookSearchCategory.books &&
          (bookId == scope.id || state.active && state.scope == scope),
    BookSearchScopeKind.currentCollection =>
      workspace.collections.any((c) => c.id == scope.id) &&
          (route != '/' || state.active),
  };
}
