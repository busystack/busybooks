import '../library/data/library_store.dart';
import '../library/data/document_access.dart';
import '../library/domain/book.dart';
import '../library/domain/book_edit.dart';
import 'workspace_model.dart';

/// Applies workspace policy when selecting storage requests, including
/// deferred visits and identity checks during book handoffs.
final class WorkspaceService {
  const WorkspaceService(this._store);
  final ReadingDataStore _store;

  Stream<WorkspaceProgress> get progress => _store.progress;
  void cancel() => _store.cancel();
  Future<WorkspaceSnapshot> snapshot() => _store.execute(const LoadSnapshot());

  // Preparing a candidate must not record a visit before navigation accepts it.
  Future<Workspace> openPath(
    String path, {
    String? expectedId,
    DocumentGrant? document,
    bool acceptChanged = false,
  }) => _store.execute(
    OpenPath(
      path,
      expectedId: expectedId,
      document: document,
      acceptChanged: acceptChanged,
      recordRecent: false,
    ),
  );
  Future<Workspace> openCollection(String id, {bool recordRecent = false}) =>
      _store.execute(OpenCollection(id, recordRecent: recordRecent));
  Future<Workspace> createCollection(String name) =>
      _store.execute(CreateCollection(name, recordRecent: false));
  Future<Workspace> renameCollection(String id, String name) =>
      _store.execute(RenameCollection(id, name));
  Future<void> deleteCollection(String id) =>
      _store.execute(DeleteCollection(id));
  Future<CollectionImport> addBooks(
    Workspace workspace,
    List<String> paths, {
    Map<String, DocumentGrant> documents = const {},
  }) => _store.execute(AddBooks(workspace.id, paths, documents: documents));
  Future<Workspace> removeBook(Workspace workspace, Book book) =>
      _store.execute(RemoveBook(workspace.id, book.id));

  Future<Book> _book(String id, StoreRequest<Book> request) async {
    final book = await _store.execute(request);
    if (book.id != id) {
      throw FormatException('Wrong book returned by ${request.name}');
    }
    return book;
  }

  Future<Book> loadBook(String id) => _book(id, LoadBook(id));
  Future<Map<String, BookSource>> availability(List<String> ids) =>
      _store.execute(CheckAvailability(ids));
  Future<Book> openMember(Book book) => _book(
    book.id,
    OpenMember(
      book.id,
      book.path,
      resolveLocation: book.source.status == BookAvailability.unverified,
    ),
  );
  Future<Book> refreshPrepared(Book prepared) async {
    final record = await _book(prepared.id, ReadBookRecord(prepared.id));
    return record.withSource(prepared.source);
  }

  Future<Book> relocate(String id, String path, {DocumentGrant? document}) =>
      _book(id, RelocateBook(id, path, document: document));
  Future<MoveStatus> moveBook(Book book, String destination) =>
      _store.execute(MoveBook(book.id, book.path, destination));
  Future<void> dismissMove(String id) => _store.execute(DismissMove(id));
  Future<void> recordVisit(WorkspaceKind kind, String id) =>
      _store.execute(RecordVisit(kind, id));
  Future<void> forgetRecent(RecentResource resource) =>
      _store.execute(ForgetRecent(resource.type, resource.resourceId));

  Future<ReadingProgress> setReadingStatus(String id, ReadingStatus status) =>
      _store.execute(SaveReading.status(id, status));
  Future<ReadingProgress> markReading(String id) =>
      _store.execute(SaveReading.mark(id));
  Future<ReadingProgress> savePosition(String id, ReadingPosition position) =>
      _store.execute(SaveReading.position(id, position));
  Future<Book> updateBook(String id, BookEdit edit) =>
      _book(id, UpdateBook(id, edit));

  Future<List<ReadingAnnotation>> annotations(String bookId) =>
      _store.execute(LoadAnnotations(bookId));
  Future<ReadingAnnotation> annotation(String id, {required String bookId}) =>
      _store.execute(LoadAnnotation(id, bookId: bookId));
  Future<void> insertAnnotation(ReadingAnnotation value) =>
      _store.execute(InsertAnnotation(value));
  Future<ReadingAnnotation> updateAnnotation(
    String id,
    AnnotationEdit edit, {
    required String bookId,
  }) => _store.execute(UpdateAnnotation(id, edit, bookId: bookId));
  Future<void> deleteAnnotation(String id) =>
      _store.execute(DeleteAnnotation(id));
  Future<void> flush() => _store.execute(const FlushStore());
}
