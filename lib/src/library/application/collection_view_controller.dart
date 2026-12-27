import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../workspace/workspace_controller.dart';
import '../domain/book.dart';

class CollectionViewState {
  const CollectionViewState({
    this.filter = 'all',
    this.selectedBook,
    this.scrollOffset = 0,
    this.sort = 'added',
    this.sidebarOverlayOpen = false,
  });
  final String filter, sort;
  final bool sidebarOverlayOpen;
  final String? selectedBook;
  final double scrollOffset;
}

/// Presentation session state belongs to a collection ID, never to the
/// global reading-data catalogue. Kept when the reader route replaces the grid.
class CollectionViewController extends Notifier<CollectionViewState> {
  CollectionViewController(this.path);
  final String path;
  @override
  CollectionViewState build() => const CollectionViewState();
  void update({
    String? filter,
    String? sort,
    String? selectedBook,
    double? scrollOffset,
    bool? sidebarOverlayOpen,
  }) {
    state = CollectionViewState(
      sidebarOverlayOpen: sidebarOverlayOpen ?? state.sidebarOverlayOpen,
      filter: filter ?? state.filter,
      sort: sort ?? state.sort,
      selectedBook: selectedBook ?? state.selectedBook,
      scrollOffset: scrollOffset ?? state.scrollOffset,
    );
  }
}

final collectionViewProvider =
    NotifierProvider.family<
      CollectionViewController,
      CollectionViewState,
      String
    >(CollectionViewController.new);

int compareCollectionBooks(Book a, Book b, String sort) => switch (sort) {
  'title' => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
  'author' => a.author.toLowerCase().compareTo(b.author.toLowerCase()),
  'series' =>
    a.series == b.series
        ? a.seriesOrder.compareTo(b.seriesOrder)
        : a.series.compareTo(b.series),
  'read' => b.read.compareTo(a.read),
  _ => (b.membershipOrder ?? 0).compareTo(a.membershipOrder ?? 0),
};

/// Sorting depends on the catalog and its reading overrides, not progress
/// notifications, transient search results or the scroll position.
final visibleCollectionBooksProvider = Provider.autoDispose
    .family<List<Book>, String>((ref, id) {
      ref.watch(
        workspaceControllerProvider.select(
          (s) => (s.workspace?.books, s.readingData),
        ),
      );
      final (filter, sort) = ref.watch(
        collectionViewProvider(id).select((v) => (v.filter, v.sort)),
      );
      final books = ref
          .read(workspaceControllerProvider)
          .books
          .where((b) => filter == 'all' || filter == b.reading.status.name)
          .toList();
      books.sort((a, b) => compareCollectionBooks(a, b, sort));
      return List.unmodifiable(books);
    });
