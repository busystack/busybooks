import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../annotations/application/annotation_drafts.dart';
import '../app/app_navigation.dart';
import '../app/command_registry.dart';
import '../book_workspace/application/book_presentation.dart';
import '../book_workspace/application/book_sidebar_controller.dart';
import '../reading/application/reader_controller.dart';
import '../workspace/workspace_controller.dart';
import '../workspace/workspace_model.dart';
import 'book_search_context.dart';
import 'book_search_pages.dart';
import 'book_search_repository.dart';
import 'book_search_state.dart';
import 'book_text_search.dart';

export 'book_search_repository.dart'
    show BookSearchCategory, BookSearchScopeKind, BookSearchScope;
export 'book_search_state.dart';

class _SearchMemory {
  const _SearchMemory(this.query, this.scope, this.identity);
  final String query;
  final BookSearchScope scope;
  final String? identity;
}

class _Activation {
  _Activation(
    this.generation,
    this.identity,
    this.targetRoute,
    this.targetBookId,
    this.originBookId,
  );
  final int generation;
  final String identity;
  final String? targetRoute, targetBookId, originBookId;
  bool dismissed = false;
  ReaderJumpRequest? deferredJump;
}

/// One window session. Only query/scope/identity memory survives dismissal;
/// result pages, requests and renderer ownership are released on close.
class BookSearchController extends Notifier<BookSearchState> {
  Timer? _timer;
  FocusNode? _returnFocus;
  final _memory = <BookSearchCategory, _SearchMemory>{};
  List<BookActionSearchResult> _actions = const [];
  final _text = BookTextSearch();
  Future<void>? _running;
  _ReaderRecovery? _readerRecovery;
  final _pages = BookSearchPages();
  bool _submitting = false, _everOpened = false;
  _Activation? _activation;
  bool _refreshAfterActivation = false;
  ProviderSubscription<BookSidebarState>? _outline;
  String? _outlineBook, _actionBookId, _actionWorkspaceId;

  String get _route =>
      ref.read(appRouterProvider).routeInformationProvider.value.uri.path;
  String? get _visibleBookId => bookIdForRoute(_route);

  @override
  BookSearchState build() {
    final events = ref
        .read(readerControllerProvider.notifier)
        .events
        .stream
        .listen((event) {
          if (!ref.mounted ||
              event['type'] != 'searchSelection' ||
              event['bookId'] != _visibleBookId) {
            return;
          }
          final reader = ref.read(readerControllerProvider.notifier);
          if (reader.interactive &&
              reader.sessionId == event['session'] &&
              reader.presentationId == event['presentation']) {
            _activate(
              category: BookSearchCategory.bookText,
              query: event['text'] as String,
            );
          }
        });
    ref.onDispose(() {
      _activation?.deferredJump?.cancel();
      _timer?.cancel();
      _text.clear();
      _outline?.close();
      unawaited(events.cancel());
      _pages.release();
    });
    ref.listen(readerControllerProvider, _readerChanged);
    ref.listen(workspaceControllerProvider, _workspaceChanged);
    ref.listen(annotationDraftsProvider.select((s) => (s.drafts, s.sources)), (
      _,
      _,
    ) {
      if (state.active &&
          (state.category == BookSearchCategory.annotations ||
              state.category == BookSearchCategory.bookmarks)) {
        _sourceChanged();
      }
    });
    final routeSource = ref.read(appRouterProvider).routeInformationProvider;
    routeSource.addListener(_routeChanged);
    ref.onDispose(() => routeSource.removeListener(_routeChanged));
    return const BookSearchState();
  }

  void _readerChanged(ReaderState? previous, ReaderState next) {
    if (!state.active || state.category != BookSearchCategory.bookText) {
      return;
    }
    final reader = ref.read(readerControllerProvider.notifier);
    final recovery = _readerRecovery;
    if (recovery != null && next.bookId == recovery.bookId) {
      if (next.error == null) recovery.errorCleared = true;
      // Closing the failed surface can publish visibility changes before
      // retry creates its replacement. Those still belong to the old error.
      if (!recovery.errorCleared && next.error == recovery.error) return;
    }
    if (next.bookId == state.bookId && next.error != null) {
      if (state.unavailable != 'reader-error' || state.loading) {
        _readerFailed(next.error!);
      }
      return;
    }
    final update = _text.receive(
      state: state,
      next: next,
      reader: reader,
      identity: selectedResult?.identity ?? _rememberedIdentity,
      refresh: _sourceChanged,
    );
    if (update != null) {
      state = update;
    } else if (ownsRoute &&
        next.bookId == state.bookId &&
        reader.canSearch &&
        (previous?.ready != true ||
            previous?.bookId != next.bookId ||
            previous?.surfaceVisible != true && next.surfaceVisible)) {
      _sourceChanged();
    }
  }

  void _workspaceChanged(WorkspaceState? previous, WorkspaceState next) {
    if (!state.active) return;
    if (state.scope.kind == BookSearchScopeKind.currentCollection &&
        !next.collections.any((c) => c.id == state.scope.id)) {
      _invalidate();
      state = state.copy(
        loading: false,
        results: const [],
        selected: -1,
        unavailable: 'collection-unavailable',
      );
      return;
    }
    if (state.category == BookSearchCategory.recent &&
        (previous?.recent != next.recent ||
            previous?.readingData != next.readingData &&
                next.recent.any(
                  (resource) =>
                      previous?.recentTitle(resource) !=
                      next.recentTitle(resource),
                ))) {
      _sourceChanged();
    }
    if ((state.category == BookSearchCategory.annotations ||
            state.category == BookSearchCategory.bookmarks) &&
        previous?.annotations != next.annotations) {
      _sourceChanged();
    }
  }

  void _routeChanged() {
    final route = _route;
    final recovery = _readerRecovery;
    if (recovery != null && !sameReaderBookRoutes(route, recovery.route)) {
      recovery.abandoned = true;
    }
    if ((!state.active && _activation == null) || route == state.originRoute) {
      return;
    }
    final activation = _activation;
    if (activation != null &&
        route == activation.targetRoute &&
        state.generation == activation.generation) {
      state = state.copy(
        originRoute: route,
        bookId: _visibleBookId,
        clearBook: _visibleBookId == null,
      );
      return;
    }
    if (activation != null) {
      close(restoreFocus: false);
      return;
    }
    if (_visibleBookId != null &&
        _visibleBookId == state.bookId &&
        state.originRoute != '/settings' &&
        bookIdForRoute(route) != null) {
      final previousRoute = state.originRoute;
      state = state.copy(originRoute: route);
      if (state.category == BookSearchCategory.bookText &&
          !sameReaderBookRoutes(previousRoute ?? '', route)) {
        _sourceChanged();
      }
      return;
    }
    close(restoreFocus: false);
  }

  bool get ownsRoute {
    if (_route == state.originRoute) return true;
    final a = _activation;
    return a != null &&
        a.generation == state.generation &&
        _route == a.targetRoute;
  }

  BookSearchContext get _context => BookSearchContext(
    route: _route,
    bookId: _visibleBookId,
    workspace: ref.read(workspaceControllerProvider),
  );

  List<BookSearchCategory> get categories {
    final context = _context, id = context.bookId;
    return context.categories(
      hasOutline:
          id != null &&
          ref.read(bookSidebarProvider(id)).outline.ordered.isNotEmpty,
    );
  }

  List<BookSearchScope> get scopes => _context.scopes(state);
  BookSearchScope defaultScope(BookSearchCategory category) =>
      _context.defaultScope(category);

  BookSearchResult? get selectedResult =>
      state.selected >= 0 && state.selected < state.results.length
      ? state.results[state.selected]
      : null;
  String? get _rememberedIdentity => _memory[state.category]?.identity;
  void _remember() {
    if (state.originRoute == null) return;
    _memory[state.category] = _SearchMemory(
      state.query,
      state.scope,
      selectedResult?.identity ?? _rememberedIdentity,
    );
  }

  void setActions(Iterable<BookActionSearchResult> actions) {
    final next = actions.toList(growable: false);
    final changed =
        next.length != _actions.length ||
        next.indexed.any((e) {
          final old = _actions[e.$1], a = e.$2;
          return old.identity != a.identity ||
              old.title != a.title ||
              old.category != a.category ||
              old.description != a.description ||
              old.disabledReason != a.disabledReason ||
              old.available != a.available ||
              old.command.shortcut?.label != a.command.shortcut?.label;
        });
    _actions = next;
    if (changed &&
        state.active &&
        state.category == BookSearchCategory.actions) {
      final generation = state.generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (ref.mounted &&
            state.active &&
            state.category == BookSearchCategory.actions &&
            generation == state.generation) {
          _publishActions();
        }
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  Future<void> open({
    BookSearchCategory? category,
    String? query,
    BookSearchScope? scope,
    Iterable<BookActionSearchResult>? actions,
  }) async {
    final route = _route, reader = ref.read(readerControllerProvider.notifier);
    final id = _visibleBookId;
    if (id != null &&
        reader.stateBookId == id &&
        !await reader.prepareChromeChange()) {
      return;
    }
    if (!ref.mounted || _route != route) return;
    _activate(category: category, query: query, scope: scope, actions: actions);
    if (query != null && _repositoryCategory(state.category)) {
      final requestedCategory = state.category, requestedScope = state.scope;
      Future<void>? pending;
      do {
        pending = _running;
        await pending;
      } while (ref.mounted &&
          state.active &&
          state.query == query &&
          state.category == requestedCategory &&
          state.scope == requestedScope &&
          !identical(pending, _running));
    }
  }

  void _activate({
    BookSearchCategory? category,
    String? query,
    BookSearchScope? scope,
    Iterable<BookActionSearchResult>? actions,
  }) {
    if (!ref.mounted) return;
    _cancelDeferredActivation();
    _activation = null;
    if (actions != null) setActions(actions);
    if (!state.active) _returnFocus = FocusManager.instance.primaryFocus;
    _remember();
    final context = _context;
    final available = categories;
    final next =
        category ??
        (_everOpened && available.contains(state.category)
            ? state.category
            : context.initialCategory(available));
    _everOpened = true;
    if (next == BookSearchCategory.actions) {
      _actionBookId = _visibleBookId;
      _actionWorkspaceId = _route == '/' || _route == '/settings'
          ? null
          : ref.read(workspaceControllerProvider).workspace?.id;
    }
    // An explicit unsupported Book Text request remains honest and visible.
    if (!available.contains(next) && next != BookSearchCategory.bookText) {
      return;
    }
    final id = context.bookId, memory = _memory[next];
    final selectedScope = context.resolve(
      next,
      state,
      requested: scope,
      remembered: memory?.scope,
    );
    final sidebar = id == null ? null : ref.read(bookSidebarProvider(id));
    state = state.copy(
      active: true,
      category: next,
      scope: selectedScope,
      bookId: id,
      clearBook: id == null,
      originRoute: _route,
      results: const [],
      selected: -1,
      query: query ?? memory?.query ?? '',
      focusRequest: state.focusRequest + 1,
      previousPanel: state.active ? state.previousPanel : sidebar?.panel,
      previousOpen: state.active ? state.previousOpen : sidebar?.open,
    );
    if (query != null && query != memory?.query) {
      _memory[next] = _SearchMemory(query, selectedScope, null);
    }
    _observeOutline(next == BookSearchCategory.chapters ? id : null);
    _schedule(immediate: query != null);
  }

  void _observeOutline(String? id) {
    if (_outlineBook == id) return;
    _outline?.close();
    _outlineBook = id;
    _outline = id == null
        ? null
        : ref.listen(bookSidebarProvider(id), (old, next) {
            if (state.active &&
                state.category == BookSearchCategory.chapters &&
                !identical(old?.outline, next.outline)) {
              _sourceChanged();
            }
          });
  }

  Future<void> toggle({
    BookSearchCategory? category,
    Iterable<BookActionSearchResult>? actions,
  }) async {
    if (state.active) {
      close();
    } else {
      await open(category: category, actions: actions);
    }
  }

  void setScope(BookSearchScope scope) {
    if (scope == state.scope || !scopes.contains(scope)) return;
    state = state.copy(scope: scope, results: const [], selected: -1);
    _memory[state.category] = _SearchMemory(state.query, scope, null);
    _schedule();
  }

  void query(String value) {
    if (value == state.query) return;
    state = state.copy(query: value, results: const [], selected: -1);
    _memory[state.category] = _SearchMemory(value, state.scope, null);
    _schedule();
  }

  void _readerFailed(String message) {
    _cancelDeferredActivation();
    _timer?.cancel();
    _timer = null;
    _text.clear();
    state = state.copy(
      generation: state.generation + 1,
      loading: false,
      results: const [],
      selected: -1,
      hasMore: false,
      clearOccurrences: true,
      error: message,
      unavailable: 'reader-error',
    );
  }

  void _invalidate({bool incrementGeneration = true}) {
    if (incrementGeneration) _cancelDeferredActivation();
    _timer?.cancel();
    _timer = null;
    _text.cancel(ref.read(readerControllerProvider.notifier), state.bookId);
    _pages.cancel();
    if (incrementGeneration) {
      state = state.copy(generation: state.generation + 1);
    }
  }

  void close({bool restoreFocus = true}) {
    if (!state.active) {
      if (_activation != null) {
        _cancelDeferredActivation();
        _activation = null;
        state = state.copy(generation: state.generation + 1);
      }
      return;
    }
    _remember();
    _invalidate();
    _activation = null;
    _pages.release();
    _outline?.close();
    _outline = null;
    _outlineBook = null;
    state = state.copy(
      active: false,
      results: const [],
      selected: -1,
      loading: false,
      hasMore: false,
      clearError: true,
      clearUnavailable: true,
      clearOccurrences: true,
    );
    final target = _returnFocus, route = _route;
    _returnFocus = null;
    if (restoreFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!ref.mounted || state.active || _route != route) return;
        if (target?.context?.mounted == true && target!.canRequestFocus) {
          target.requestFocus();
        } else {
          final reader = ref.read(readerControllerProvider.notifier);
          if (reader.stateBookId == _visibleBookId && reader.interactive) {
            final generation = state.generation, bookId = _visibleBookId;
            unawaited(
              reader.focusPublication(
                isCurrent: () =>
                    ref.mounted &&
                    !state.active &&
                    state.generation == generation &&
                    _route == route &&
                    _visibleBookId == bookId,
              ),
            );
          }
        }
      });
    }
  }

  void select(int index) {
    if (state.results.isEmpty) return;
    state = state.copy(selected: index.clamp(0, state.results.length - 1));
    _remember();
  }

  void moveSelection(int delta) => select(
    state.selected < 0 && delta < 0
        ? state.results.length - 1
        : state.selected + delta,
  );

  bool accepts(BookSearchResult result, int generation) =>
      ref.mounted &&
      ownsRoute &&
      generation == state.generation &&
      _activationOwnsBook &&
      (state.active && state.results.any((r) => identical(r, result)) ||
          _activation?.dismissed == true &&
              _activation?.generation == generation &&
              _activation?.identity == result.identity) &&
      switch (result) {
        BookTextSearchResult() =>
          result.bookId == state.bookId &&
              ref.read(readerControllerProvider.notifier).sessionId ==
                  result.session,
        BookActionSearchResult() =>
          (result.command.scope != BusyBooksCommandScope.documentView ||
                  _actionBookId != null &&
                      _actionBookId == _visibleBookId &&
                      ref.read(workspaceControllerProvider).openedBook?.id ==
                          _actionBookId) &&
              (_actionWorkspaceId == null ||
                  ref.read(workspaceControllerProvider).workspace?.id ==
                      _actionWorkspaceId),
        ChapterSearchResult() =>
          result.bookId == state.bookId && _sameChapterSource(result),
        _ => true,
      };

  bool _sameChapterSource(ChapterSearchResult result) =>
      BookSearchPages.sameChapter(
        result,
        ref.read(bookSidebarProvider(result.bookId)).outline,
      );

  bool get _activationOwnsBook {
    final activation = _activation;
    if (activation == null) return true;
    final current = ref.read(workspaceControllerProvider).openedBook?.id;
    return current == activation.originBookId ||
        current == activation.targetBookId;
  }

  bool beginActivation(
    BookSearchResult result,
    int generation, {
    String? targetRoute,
    String? targetBookId,
  }) {
    // A later explicit activation supersedes a handoff still waiting for its
    // renderer. Cancelling it must not release or refresh the new activation.
    if (_activation != null && _activation!.deferredJump == null) return false;
    if (!accepts(result, generation)) return false;
    _cancelDeferredActivation(preserveRefresh: true);
    _activation = _Activation(
      generation,
      result.identity,
      targetRoute,
      targetBookId,
      ref.read(workspaceControllerProvider).openedBook?.id,
    );
    return true;
  }

  void _cancelDeferredActivation({bool preserveRefresh = false}) {
    final activation = _activation;
    if (activation?.deferredJump == null) return;
    _activation = null;
    if (!preserveRefresh) _refreshAfterActivation = false;
    activation!.deferredJump!.cancel();
  }

  /// Keep only this activation's ownership until its deferred passage jump is
  /// sent or abandoned. A narrow dismissal may already have released the rows.
  void retainDeferredActivation(ReaderJumpRequest request) {
    final activation = _activation;
    if (activation == null ||
        activation.targetBookId != request.bookId ||
        activation.generation != state.generation) {
      request.cancel();
      return;
    }
    activation.deferredJump?.cancel();
    activation.deferredJump = request;
    unawaited(
      request.finished.then((_) {
        if (!ref.mounted ||
            !identical(_activation, activation) ||
            !identical(activation.deferredJump, request)) {
          return;
        }
        activation.deferredJump = null;
        endActivation();
      }),
    );
  }

  void endActivation() {
    if (_activation?.deferredJump != null) return;
    _activation = null;
    if (_refreshAfterActivation) {
      _refreshAfterActivation = false;
      if (ref.mounted && state.active && ownsRoute) {
        _schedule(immediate: true, preserveResults: true);
      }
    }
  }

  /// A narrow activation releases displayed results while retaining only its
  /// captured request guard until the final native/route handoff completes.
  void dismissForActivation() {
    final activation = _activation;
    if (activation == null) {
      close(restoreFocus: false);
      return;
    }
    if (!state.active) return;
    _remember();
    _invalidate(incrementGeneration: false);
    activation.dismissed = true;
    _pages.release();
    _outline?.close();
    _outline = null;
    _outlineBook = null;
    _returnFocus = null;
    state = state.copy(
      active: false,
      results: const [],
      selected: -1,
      loading: false,
      hasMore: false,
    );
  }

  void didActivateResult(BookSearchResult result) {
    if (result is BookTextSearchResult) {
      final index = result.match['index'];
      final local = state.results.indexWhere(
        (r) => r.identity == result.identity,
      );
      final absolute = index is int
          ? index
          : local < 0
          ? null
          : state.resultOffset + local;
      if (absolute != null) state = state.copy(activeOccurrence: absolute);
    }
  }

  SavedSearch _savedSearch() {
    final notes = ref.read(annotationDraftsProvider);
    return SavedSearch(state.category, state.query, state.scope, [
      for (final entry in notes.drafts.entries)
        if (notes.sources[entry.key] case final source?
            when state.scope.kind != BookSearchScopeKind.thisBook ||
                source.bookId == state.scope.id)
          (
            source: source,
            note: entry.value.text,
            creating: entry.value.creating && !entry.value.creationWritten,
          ),
    ]);
  }

  Future<bool> validateResult(BookSearchResult result, int generation) async {
    if (!accepts(result, generation)) return false;
    if (result is AnnotationSearchResult ||
        result is BookMetadataSearchResult) {
      final valid = await ref
          .read(readingDataStoreProvider)
          .validateRecord(
            _savedSearch(),
            bookId: result is AnnotationSearchResult
                ? result.annotation.bookId
                : (result as BookMetadataSearchResult).book.id,
            annotationId: result is AnnotationSearchResult
                ? result.annotation.id
                : null,
            sourceDigest: result is AnnotationSearchResult
                ? result.sourceDigest
                : (result as BookMetadataSearchResult).sourceDigest,
          );
      return valid && accepts(result, generation);
    }
    if (result is RecentBookSearchResult) {
      return ref
              .read(workspaceControllerProvider)
              .recent
              .any(
                (r) =>
                    r.kind == result.resource.kind &&
                    r.resourceId == result.resource.resourceId,
              ) &&
          accepts(result, generation);
    }
    return accepts(result, generation);
  }

  Future<void> retry() async {
    if (!ref.mounted || !state.active || !ownsRoute) return;
    final reader = ref.read(readerControllerProvider.notifier);
    final renderer = ref.read(readerControllerProvider);
    final id = state.bookId, route = _route;
    final pending = _readerRecovery;
    if (state.category == BookSearchCategory.bookText &&
        pending?.bookId == id &&
        pending != null &&
        sameReaderBookRoutes(pending.route, route)) {
      return;
    }
    if (state.category != BookSearchCategory.bookText ||
        id == null ||
        renderer.bookId != id ||
        renderer.error == null) {
      _schedule(immediate: true);
      return;
    }
    // A renderer recovery is owned by the visible publication, independently
    // of query edits. Its readiness listener always submits the latest query.
    if (bookIdForRoute(route) != id || reader.suspended) {
      state = state.copy(
        loading: false,
        clearError: true,
        unavailable: 'needs-reading',
      );
      return;
    }
    final recovery = _ReaderRecovery(id, route, renderer.error!);
    _readerRecovery = recovery;
    bool current() =>
        ref.mounted &&
        !recovery.abandoned &&
        sameReaderBookRoutes(_route, route) &&
        ref.read(workspaceControllerProvider).openedBook?.id == id;
    if (!current()) {
      _readerRecovery = null;
      return;
    }
    _invalidate();
    state = state.copy(
      loading: true,
      clearError: true,
      unavailable: 'reader-loading',
    );
    try {
      await reader.retry(id, isCurrent: current);
    } catch (error) {
      if (current() &&
          state.active &&
          state.category == BookSearchCategory.bookText &&
          state.bookId == id) {
        _readerFailed(error.toString());
      }
    } finally {
      if (identical(_readerRecovery, recovery)) _readerRecovery = null;
    }
  }

  bool _repositoryCategory(BookSearchCategory c) =>
      c == BookSearchCategory.books ||
      c == BookSearchCategory.annotations ||
      c == BookSearchCategory.bookmarks;
  void _sourceChanged() {
    if (_activation != null) {
      _refreshAfterActivation = true;
      return;
    }
    _schedule();
  }

  void _schedule({bool immediate = false, bool preserveResults = false}) {
    final selected = selectedResult?.identity ?? _rememberedIdentity;
    _invalidate();
    if (!_repositoryCategory(state.category) || state.waitingForInput) {
      _pages.release();
    }
    state = state.copy(
      results: preserveResults ? state.results : const [],
      selected: preserveResults ? state.selected : -1,
      loading: !state.waitingForInput,
      hasMore: false,
      resultOffset: 0,
      clearOccurrences: true,
      clearError: true,
      clearUnavailable: true,
    );
    if (!state.active || state.waitingForInput) return;
    final generation = state.generation;
    if (immediate ||
        state.category == BookSearchCategory.actions && state.query.isEmpty) {
      _running = _run(generation, selected);
    } else {
      _timer = Timer(const Duration(milliseconds: 120), () {
        _timer = null;
        _running = _run(generation, selected);
      });
    }
  }

  Future<bool> submit({bool requireSelection = true}) async {
    if (_submitting || !state.active || state.waitingForInput) return false;
    _submitting = true;
    final generation = state.generation;
    try {
      if (_timer?.isActive == true) {
        _timer!.cancel();
        _timer = null;
        _running = _run(generation, _rememberedIdentity);
      }
      await _running;
      return _current(generation) &&
          !state.loading &&
          state.error == null &&
          state.unavailable == null &&
          (!requireSelection || selectedResult != null);
    } finally {
      _submitting = false;
    }
  }

  bool _current(int generation) =>
      ref.mounted &&
      state.active &&
      state.generation == generation &&
      ownsRoute;

  void _savedRecordsChanged() {
    if (ref.mounted && state.active && _repositoryCategory(state.category)) {
      _sourceChanged();
    }
  }

  Future<void> _searchPublication() async {
    final reader = ref.read(readerControllerProvider.notifier),
        id = state.bookId;
    final book = ref.read(workspaceControllerProvider).bookById(id);
    if (id == null ||
        book?.textInteraction != true ||
        book?.available != true) {
      state = state.copy(loading: false, unavailable: 'book-text-unavailable');
      return;
    }
    final readerError = ref.read(readerControllerProvider).error;
    if (reader.stateBookId == id && readerError != null) {
      _readerFailed(readerError);
      return;
    }
    if (reader.stateBookId != id || !reader.canSearch) {
      state = state.copy(
        loading:
            reader.stateBookId == id &&
            !reader.suspended &&
            readerError == null,
        unavailable: reader.suspended || reader.stateBookId != id
            ? 'needs-reading'
            : 'reader-loading',
      );
      return;
    }
    state = state.copy(clearUnavailable: true);
    await _text.start(reader, state);
  }

  Future<void> _run(
    int generation,
    String? selected, {
    bool append = false,
  }) async {
    if (!_current(generation) || state.waitingForInput) return;
    try {
      if (state.category == BookSearchCategory.bookText) {
        await _searchPublication();
        return;
      }
      if (_repositoryCategory(state.category)) {
        await _pages.saved(
          store: ref.read(readingDataStoreProvider),
          search: _savedSearch(),
          append: append,
          selected: selected,
          read: () => state,
          publish: (page) => state = page,
          isCurrent: () => _current(generation),
          onChanged: _savedRecordsChanged,
        );
        return;
      }
      if (state.category == BookSearchCategory.actions) {
        _publishActions();
        return;
      }
      state = _pages.local(
        state,
        selected,
        append: append,
        workspace: ref.read(workspaceControllerProvider),
        outline:
            state.category == BookSearchCategory.chapters &&
                state.bookId != null
            ? ref.read(bookSidebarProvider(state.bookId!)).outline
            : null,
      );
    } on Object catch (error) {
      if (_current(generation)) {
        state =
            error is WorkspaceException &&
                error.kind == FailureKind.searchUnavailable
            ? state.copy(
                loading: false,
                results: const [],
                selected: -1,
                hasMore: false,
                unavailable: 'source-unavailable',
              )
            : state.copy(loading: false, error: error.toString());
      }
    }
  }

  Future<void> showMore() async {
    if (state.loading || !state.hasMore || !ownsRoute) return;
    final generation = state.generation, selected = selectedResult?.identity;
    if (state.category == BookSearchCategory.bookText) {
      await _text.loadWindow(
        ref.read(readerControllerProvider.notifier),
        state.resultOffset + state.results.length,
      );
    } else {
      state = state.copy(loading: true);
      _running = _run(generation, selected, append: true);
      await _running;
    }
  }

  Future<bool> selectOccurrence(int delta) async {
    if (state.category != BookSearchCategory.bookText ||
        !await submit(requireSelection: false)) {
      return false;
    }
    final generation = state.generation,
        reader = ref.read(readerControllerProvider.notifier);
    final total = state.totalOccurrences ?? 0;
    if (total == 0) return false;
    final active = state.activeOccurrence;
    final target = active == null
        ? (delta < 0 ? total - 1 : 0)
        : (active + delta) % total;
    if (target < state.resultOffset ||
        target >= state.resultOffset + state.results.length) {
      if (!await _text.loadWindow(reader, target)) return false;
    }
    if (!_current(generation)) return false;
    select(target - state.resultOffset);
    state = state.copy(activeOccurrence: target);
    return selectedResult is BookTextSearchResult;
  }

  void _publishActions() {
    final identity = selectedResult?.identity ?? _rememberedIdentity;
    final results = matchingActions(_actions, state.query.trim());
    state = state.copy(
      results: results,
      selected: searchSelectionIndex(results, identity),
      loading: false,
    );
  }
}

class _ReaderRecovery {
  _ReaderRecovery(this.bookId, this.route, this.error);
  final String bookId, route, error;
  bool errorCleared = false, abandoned = false;
}

final bookSearchSessionProvider =
    NotifierProvider<BookSearchController, BookSearchState>(
      BookSearchController.new,
    );
