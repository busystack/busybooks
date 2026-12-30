import 'dart:async';
import 'dart:collection';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../library/data/library_store.dart';
import '../library/data/document_access.dart';
import '../library/domain/book.dart';
import '../library/domain/book_edit.dart';
import 'workspace_model.dart';
import 'workspace_service.dart';

final readingDataStoreProvider = Provider<ReadingDataStore>(
  (ref) => throw StateError('Reading data store was not injected'),
);
final workspaceServiceProvider = Provider<WorkspaceService>(
  (ref) => WorkspaceService(ref.read(readingDataStoreProvider)),
);

final class AvailabilityFailure {
  const AvailabilityFailure(this.collectionId, this.start, this.kind);
  final String collectionId;
  final int start;
  final FailureKind kind;
}

/// Position writes replace one existing row in a frozen collection. Share
/// the membership index, keeping at most one override across successive saves.
final class _CatalogProgress extends UnmodifiableMapBase<String, Book> {
  _CatalogProgress._(this._base, this.keys, this._entry);

  final Map<String, Book> _base;
  @override
  final Iterable<String> keys;
  final Book _entry;

  factory _CatalogProgress(Map<String, Book> catalog, Book entry) {
    if (catalog is _CatalogProgress) {
      if (catalog._entry.id == entry.id) {
        return _CatalogProgress._(catalog._base, catalog.keys, entry);
      }
      // A final source save may have arrived after staging the new member.
      catalog = Map<String, Book>.unmodifiable(catalog);
    }
    return _CatalogProgress._(catalog, catalog.keys, entry);
  }

  @override
  Book? operator [](Object? key) => key == _entry.id ? _entry : _base[key];

  @override
  bool containsKey(Object? key) => _base.containsKey(key);
}

final class WorkspaceState {
  factory WorkspaceState({
    Workspace? workspace,
    Book? openedBook,
    Map<String, Book> readingData = const {},
    List<ReadingAnnotation> annotations = const [],
    List<RecentResource> recent = const [],
    List<CollectionSummary> collections = const [],
    List<PendingMove> moves = const [],
    bool loading = false,
    FailureKind? error,
    WorkspaceProgress progress = const WorkspaceProgress(),
  }) => const WorkspaceState.empty().copy(
    workspace: workspace,
    openedBook: openedBook,
    readingData: readingData,
    annotations: annotations,
    recent: recent,
    collections: collections,
    moves: moves,
    loading: loading,
    error: error,
    progress: progress,
  );
  const WorkspaceState.empty() : this._();
  const WorkspaceState._({
    this.workspace,
    this.openedBook,
    this.stagedBook,
    this.readingData = const {},
    this.annotations = const [],
    this.recent = const [],
    this.collections = const [],
    this.moves = const [],
    this.loading = false,
    this.error,
    this.availabilityFailure,
    this.progress = const WorkspaceProgress(),
  });
  final Workspace? workspace;
  final Book? openedBook;
  // The catalog holds lightweight rows. Only the live publication and one
  // pending handoff need full chapter destinations and page labels.
  final Book? stagedBook;
  final Map<String, Book> readingData;
  final List<ReadingAnnotation> annotations;
  final List<RecentResource> recent;
  final List<CollectionSummary> collections;
  final List<PendingMove> moves;
  final bool loading;
  final FailureKind? error;
  final AvailabilityFailure? availabilityFailure;
  final WorkspaceProgress progress;
  String? get collectionId =>
      workspace?.editable == true ? workspace!.id : null;
  String recentTitle(RecentResource resource) =>
      readingData[resource.bookId]?.title ?? resource.title;
  Book merge(Book book) =>
      readingData[book.id]?.inMembership(book.membershipOrder) ?? book;
  List<Book> get books =>
      List.unmodifiable(workspace?.books.map(merge) ?? const <Book>[]);
  Book? bookById(String? id) {
    if (id == null) return null;
    if (openedBook?.id == id) return openedBook;
    if (stagedBook?.id == id) return stagedBook;
    return readingData[id];
  }

  WorkspaceState copy({
    Workspace? workspace,
    Book? openedBook,
    Book? stagedBook,
    bool clearStaged = false,
    bool clearWorkspace = false,
    bool clearBook = false,
    Map<String, Book>? readingData,
    List<ReadingAnnotation>? annotations,
    List<RecentResource>? recent,
    List<CollectionSummary>? collections,
    List<PendingMove>? moves,
    bool? loading,
    FailureKind? error,
    AvailabilityFailure? availabilityFailure,
    bool clearAvailabilityFailure = false,
    bool clearError = false,
    WorkspaceProgress? progress,
  }) => WorkspaceState._(
    workspace: clearWorkspace ? null : workspace ?? this.workspace,
    openedBook: clearBook ? null : openedBook ?? this.openedBook,
    stagedBook: clearStaged || clearWorkspace || clearBook
        ? null
        : stagedBook ?? this.stagedBook,
    readingData: switch (readingData) {
      null => this.readingData,
      _CatalogProgress() => readingData,
      _ => Map.unmodifiable(readingData),
    },
    annotations: annotations == null
        ? this.annotations
        : List.unmodifiable(annotations),
    recent: recent == null ? this.recent : List.unmodifiable(recent),
    collections: collections == null
        ? this.collections
        : List.unmodifiable(collections),
    moves: moves == null ? this.moves : List.unmodifiable(moves),
    loading: loading ?? this.loading,
    error: clearError ? null : error ?? this.error,
    availabilityFailure:
        clearAvailabilityFailure || clearWorkspace || workspace?.isBook == true
        ? null
        : availabilityFailure ?? this.availabilityFailure,
    progress: progress ?? this.progress,
  );
}

class WorkspaceController extends Notifier<WorkspaceState> {
  Future<void> _tail = Future.value(), _navigation = Future.value();
  int _availabilityRevision = 0;
  WorkspaceService get service => ref.read(workspaceServiceProvider);
  Future<T> navigate<T>(Future<T> Function() action) {
    final next = _navigation.then((_) => action());
    _navigation = next.then<void>((_) {}).catchError((Object _) {});
    return next;
  }

  @override
  WorkspaceState build() {
    final subscription = service.progress.listen((p) {
      if (ref.mounted) state = state.copy(progress: p);
    });
    ref.onDispose(() => unawaited(subscription.cancel()));
    Future.microtask(() => refresh().catchError((Object _) {}));
    return const WorkspaceState.empty();
  }

  Future<T> _perform<T>(
    Future<T> Function() body, {
    bool loading = false,
    bool publishError = true,
  }) {
    final operation = _tail.then((_) => loading ? _whileLoading(body) : body());
    _tail = operation.then<void>((_) {}).catchError((Object error) {
      final kind = FailureKind.classify(error);
      if (publishError && ref.mounted && kind != FailureKind.cancelled) {
        state = state.copy(error: kind);
      }
    });
    return operation;
  }

  Future<T> _whileLoading<T>(Future<T> Function() body) async {
    state = state.copy(
      loading: true,
      progress: const WorkspaceProgress(),
      clearError: true,
    );
    try {
      return await body();
    } finally {
      if (ref.mounted) state = state.copy(loading: false);
    }
  }

  Future<void> _refresh() async {
    final data = await service.snapshot();
    if (!ref.mounted) return;
    state = state.copy(
      moves: data.moves,
      recent: data.recent,
      collections: data.collections,
    );
  }

  Future<void> afterRestore() => _perform(() async {
    _availabilityRevision++;
    state = state.copy(
      clearWorkspace: true,
      clearBook: true,
      readingData: {},
      annotations: [],
      clearError: true,
    );
    await _refresh();
  });
  Future<void> refresh() => _perform(_refresh);
  Future<Workspace> preparePath(
    String path, {
    String? expectedId,
    DocumentGrant? document,
    bool acceptChanged = false,
  }) => _perform(
    () => service.openPath(
      path,
      expectedId: expectedId,
      document: document,
      acceptChanged: acceptChanged,
    ),
    loading: true,
  );
  Future<Workspace> prepareCollection(String name) =>
      _perform(() => service.createCollection(name), loading: true);
  Future<void> createCollection(String name) async =>
      activateWorkspace(await prepareCollection(name));
  Future<Workspace> loadCollection(String id) =>
      _perform(() => service.openCollection(id), loading: true);
  Future<bool> openCollection(
    String id, {
    Future<bool> Function()? validate,
  }) async => activateWorkspace(await loadCollection(id), validate: validate);
  Future<Workspace> openPath(
    String path, {
    String? expectedId,
    bool acceptChanged = false,
  }) async {
    final workspace = await preparePath(
      path,
      expectedId: expectedId,
      acceptChanged: acceptChanged,
    );
    await activateWorkspace(workspace);
    return workspace;
  }

  void _cacheBooks(
    Iterable<Book> books, {
    bool stage = false,
    List<RecentResource>? recent,
  }) {
    final values = {for (final book in books) book.id: book};
    if (values.isEmpty) return;
    final active = values[state.openedBook?.id];
    if (state.collectionId != null) {
      state = state.copy(
        readingData: {
          ...state.readingData,
          for (final book in values.values)
            if (state.readingData.containsKey(book.id))
              book.id: book.asCatalogEntry(),
        },
        openedBook: active,
        recent: recent,
        stagedBook: stage && active == null
            ? values.values.single
            : values[state.stagedBook?.id],
      );
      return;
    }
    // A handoff may need both the live book and its candidate. A third
    // standalone book is reloaded by ID. Drafts have their own lifetime.
    state = state.copy(
      readingData: {
        if (active != null)
          ...state.readingData
        else if (state.openedBook case final current?)
          current.id: current,
        ...values,
      },
      openedBook: active,
      recent: recent,
      workspace: active != null && state.workspace?.isBook == true
          ? Workspace.forBook(active)
          : null,
    );
  }

  Future<bool> activateWorkspace(
    Workspace workspace, {
    Future<bool> Function()? validate,
    bool keepCollection = false,
    bool Function()? accept,
  }) => _perform(() async {
    // Closing the outgoing reader can save a newer position for this same
    // book. Carry over only the source and token from preparation.
    Book? book;
    if (workspace.isBook) {
      book = await service.refreshPrepared(workspace.books.single);
      await _loadAnnotations(book.id);
    }
    if (validate != null && !await validate()) return false;
    // Make the final routing decision and publish in the same turn. A veto
    // must leave both the outgoing workspace and its visit history intact.
    if (accept != null && !accept()) return false;
    if (book == null) {
      _publishCollection(workspace, clearBook: true);
    } else {
      _cacheBooks([book], stage: true);
      activateLoadedBook(book.id, standalone: !keepCollection);
    }
    await _recordVisit(workspace.kind, workspace.id);
    return true;
  });
  void _publishCollection(Workspace workspace, {bool clearBook = false}) {
    final active = clearBook ? null : state.openedBook;
    state = state.copy(
      workspace: workspace,
      clearBook: clearBook,
      clearStaged: true,
      clearAvailabilityFailure: true,
      readingData: {
        for (final book in workspace.books) book.id: book,
        if (active != null && workspace.books.any((b) => b.id == active.id))
          active.id: active.asCatalogEntry(),
      },
      annotations: state.annotations
          .where((a) => a.bookId == active?.id)
          .toList(),
    );
    unawaited(_checkAvailability(workspace));
  }

  Future<void> retryAvailability(AvailabilityFailure failure) async {
    if (!identical(state.availabilityFailure, failure) ||
        state.collectionId != failure.collectionId) {
      return;
    }
    final workspace = state.workspace!;
    state = state.copy(clearAvailabilityFailure: true);
    await _checkAvailability(workspace, start: failure.start);
  }

  Future<void> _checkAvailability(Workspace workspace, {int start = 0}) async {
    final revision = ++_availabilityRevision;
    bool current() =>
        ref.mounted &&
        revision == _availabilityRevision &&
        state.collectionId == workspace.id;
    final books = workspace.books;
    // Check in small, interruptible worker requests. Publish a preview
    // promptly, then double the batch so copying immutable maps stays linear.
    final pending = <String, BookSource>{};
    var batchSize = 64;
    void publish(int end) {
      // A later opening or relocation owns its verified path and token.
      _cacheBooks([
        for (final original in books.getRange(end - pending.length, end))
          if (state.bookById(original.id) case final cached?
              when identical(cached.source, original.source))
            cached.withSource(pending[original.id]!),
      ]);
      pending.clear();
    }

    while (start < books.length && current()) {
      final ids = books.skip(start).take(64).map((b) => b.id).toList();
      try {
        final batch = await service.availability(ids);
        if (!current()) return;
        if (batch.length != ids.length || !ids.every(batch.containsKey)) {
          throw const FormatException('Incomplete availability response');
        }
        pending.addAll(batch);
      } catch (error) {
        if (!current()) return;
        publish(start);
        state = state.copy(
          availabilityFailure: AvailabilityFailure(
            workspace.id,
            start,
            FailureKind.classify(error),
          ),
        );
        return;
      }
      start += ids.length;
      if (pending.length >= batchSize || start == books.length) {
        publish(start);
        batchSize *= 2;
      }
    }
  }

  Future<Book> prepareBook(Book book) =>
      _perform(() => service.openMember(book), loading: true);
  Future<Book> loadBook(
    String id, {
    bool activate = false,
    bool Function()? isCurrent,
  }) => _perform(() async {
    final book = await service.loadBook(id);
    if (isCurrent != null && !isCurrent()) return book;
    _cacheBooks([book], stage: true);
    await _loadAnnotations(id);
    if (activate && (isCurrent?.call() ?? true)) {
      activateLoadedBook(id);
      await _recordVisit(WorkspaceKind.book, id);
    }
    return book;
  });

  // Commit synchronously with routing, after asynchronous result validation.
  void activateLoadedBook(String id, {bool standalone = false}) {
    final book = state.bookById(id);
    if (book == null) throw StateError('Book is no longer loaded');
    final leavingCollection = standalone && state.workspace?.isBook == false;
    if (leavingCollection) _availabilityRevision++;
    state = state.copy(
      openedBook: book,
      clearStaged: true,
      readingData: leavingCollection ? {id: book} : null,
      workspace: standalone || state.workspace?.isBook != false
          ? Workspace.forBook(book)
          : null,
    );
  }

  Future<bool> activateBook(Book book, {Future<bool> Function()? validate}) =>
      activateWorkspace(
        Workspace.forBook(book),
        keepCollection: true,
        validate: validate,
      );

  Future<void> openBook(Book book) async =>
      activateBook(await prepareBook(book));
  Future<void> _loadAnnotations(String id) async {
    final values = await service.annotations(id);
    state = state.copy(
      annotations: [
        ...state.annotations.where(
          (a) => a.bookId == state.openedBook?.id && a.bookId != id,
        ),
        ...values,
      ],
    );
  }

  Future<void> refreshWorkspace() => _perform(() async {
    final workspace = state.workspace;
    if (workspace != null && !workspace.isBook) {
      final next = await service.openCollection(
        workspace.id,
        recordRecent: false,
      );
      _publishCollection(next);
    }
    await _refresh();
  }, loading: true);
  // The picker or menu may have opened before another workspace was queued.
  // Resolve the captured ID again inside the queue, never retarget an edit.
  Workspace? _activeCollection(String? id) =>
      id != null && state.collectionId == id ? state.workspace : null;

  Future<List<ImportResult>> addBooks(
    List<String> paths, {
    String? collectionId,
    Map<String, DocumentGrant> documents = const {},
  }) {
    final owner = collectionId ?? state.collectionId;
    final requested = List<String>.unmodifiable(paths);
    return _perform(() async {
      final collection = _activeCollection(owner);
      if (collection == null) {
        return [
          for (final path in requested)
            (path: path, status: ImportStatus.cancelled, failure: null),
        ];
      }
      return _whileLoading(() async {
        final result = await service.addBooks(
          collection,
          requested,
          documents: documents,
        );
        _publishCollection(result.workspace);
        await _refresh();
        return result.results;
      });
    });
  }

  Future<void> removeBook(Book book, {String? collectionId}) {
    final owner = collectionId ?? state.collectionId;
    return _perform(() async {
      final collection = _activeCollection(owner);
      if (collection == null) return;
      _publishCollection(await service.removeBook(collection, book));
      await _refresh();
    });
  }

  Future<void> renameCollection(String id, String name) => _perform(() async {
    if (_activeCollection(id) == null) return;
    final workspace = await service.renameCollection(id, name);
    state = state.copy(workspace: workspace);
    await _refresh();
  });
  Future<void> deleteCollection(String id, {void Function()? onDeleted}) =>
      _perform(() async {
        if (_activeCollection(id) == null) return;
        await service.deleteCollection(id);
        if (state.workspace?.id == id) {
          _availabilityRevision++;
          state = state.copy(
            clearWorkspace: true,
            clearBook: true,
            readingData: {},
            annotations: [],
          );
          // The collection page can unmount while Recent refreshes. Complete
          // the handoff in the same turn that clears its active workspace.
          onDeleted?.call();
        }
        await _refresh();
      });
  Future<Book> relocate(
    String id,
    String path, {
    Book? entry,
    DocumentGrant? document,
  }) => _perform(() async {
    final book = await service.relocate(id, path, document: document);
    _cacheBooks([book]);
    await _refresh();
    return book;
  }, loading: true);
  Future<MoveStatus> moveBook(Book selected, String destination) =>
      _perform(() async {
        try {
          return await service.moveBook(selected, destination);
        } finally {
          await _refresh();
          _cacheBooks([await service.loadBook(selected.id)]);
        }
      }, loading: true);
  Future<void> dismissMove(String id) => _perform(() async {
    await service.dismissMove(id);
    await _refresh();
  }, loading: true);
  Future<void> _recordVisit(WorkspaceKind kind, String id) async {
    await service.recordVisit(kind, id);
    await _refresh();
  }

  Future<void> recordBookOpen(String id) =>
      _perform(() => _recordVisit(WorkspaceKind.book, id));
  Future<void> forgetRecent(RecentResource resource) => _perform(() async {
    await service.forgetRecent(resource);
    await _refresh();
  });
  void cancel() => service.cancel();
  Future<void> closeWorkspace() => _perform(() async {
    _availabilityRevision++;
    state = state.copy(
      clearWorkspace: true,
      clearBook: true,
      readingData: {},
      annotations: [],
    );
  });
  Future<void> updateBook(String id, BookEdit edit) => _perform(() async {
    final value = await service.updateBook(id, edit);
    List<RecentResource>? recent;
    if (edit is BookProperties ||
        edit is PublicationMetadata && edit.title != null) {
      final index = state.recent.indexWhere((r) => r.bookId == id);
      if (index >= 0 && state.recent[index].title != value.title) {
        recent = state.recent.toList();
        recent[index] = RecentResource.withTitle(recent[index], value.title);
      }
    }
    final cached = state.bookById(id);
    _cacheBooks([
      cached == null
          ? value
          : value
                .withSource(cached.source)
                .inMembership(cached.membershipOrder),
    ], recent: recent);
  }, publishError: edit is! BookAppearance);

  Future<void> savePosition(String id, ReadingPosition position) =>
      _saveReading(
        id,
        () => service.savePosition(id, position),
        publishError: false,
      );
  Future<void> markReading(String id) =>
      _saveReading(id, () => service.markReading(id));
  Future<void> setReadingStatus(String id, ReadingStatus status) =>
      _saveReading(id, () => service.setReadingStatus(id, status));

  Future<void> _saveReading(
    String id,
    Future<ReadingProgress> Function() write, {
    bool publishError = true,
  }) => _perform(() async {
    final reading = await write();
    final cached = state.bookById(id);
    if (cached == null) return;
    final updated = cached.withReading(reading);
    final entry = state.readingData[id];
    if (state.collectionId != null &&
        state.openedBook?.id == id &&
        entry != null) {
      state = state.copy(
        openedBook: updated,
        readingData: _CatalogProgress(
          state.readingData,
          entry.withReading(reading),
        ),
      );
    } else {
      _cacheBooks([updated]);
    }
  }, publishError: publishError);

  Future<ReadingAnnotation> readAnnotation(
    String id, {
    required String bookId,
  }) async {
    final repository = service;
    await _tail;
    return repository.annotation(id, bookId: bookId);
  }

  // Drafts and annotation actions own these failures. Returning the error keeps
  // their retry/transaction contracts without publishing private SQL on Home.
  Future<void> saveAnnotation(ReadingAnnotation annotation) =>
      _perform(() async {
        await service.insertAnnotation(annotation);
        if (state.bookById(annotation.bookId) == null) return;
        state = state.copy(
          annotations: [
            for (final a in state.annotations)
              if (a.id != annotation.id) a,
            annotation,
          ],
        );
      }, publishError: false);
  Future<void> updateAnnotation(
    String id,
    AnnotationEdit edit, {
    required String bookId,
  }) => _perform(() async {
    final value = await service.updateAnnotation(id, edit, bookId: bookId);
    state = state.copy(
      annotations: [
        for (final a in state.annotations)
          if (a.id == id) value else a,
      ],
    );
  }, publishError: false);

  // Only the draft coordinator can settle pending writes before this mutation.
  Future<void> removeAnnotationRecord(String id) => _perform(() async {
    await service.deleteAnnotation(id);
    state = state.copy(
      annotations: state.annotations.where((a) => a.id != id).toList(),
    );
  }, publishError: false);

  Future<void> flush() async {
    await _tail;
    await service.flush();
  }
}

/// The Welcome overlay lasts only as long as its route. Desktop visibility
/// uses the shared workspace sidebar preference.
class WelcomeSidebarOverlay extends Notifier<bool> {
  @override
  bool build() => false;

  void setOpen(bool open) => state = open;
}

final welcomeSidebarOverlayProvider =
    NotifierProvider.autoDispose<WelcomeSidebarOverlay, bool>(
      WelcomeSidebarOverlay.new,
    );

final workspaceControllerProvider =
    NotifierProvider<WorkspaceController, WorkspaceState>(
      WorkspaceController.new,
    );
