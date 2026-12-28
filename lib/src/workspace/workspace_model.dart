import '../core/operation_failure.dart';
import '../library/domain/book.dart';

export '../core/operation_failure.dart' show FailureKind, OperationFailure;

enum WorkspaceKind { book, collection }

final class WorkspaceProgress {
  const WorkspaceProgress({this.done = 0, this.total = 0, this.name});

  final int done, total;
  final String? name;
  double? get fraction => total > 0 ? done / total : null;
}

final class Workspace {
  factory Workspace(Map value) {
    final kind = WorkspaceKind.values.byName(value['kind'] as String);
    final books = List<Book>.unmodifiable(
      (value['books'] as List).cast<Map>().map(Book.new),
    );
    final id = value['id'] as String;
    if (kind == WorkspaceKind.book &&
        (books.length != 1 || books.single.id != id)) {
      throw const FormatException('Workspace does not identify its book');
    }
    return Workspace._(
      id,
      kind,
      value['path'] as String? ?? '',
      value['name'] as String? ?? '',
      books,
    );
  }

  Workspace.forBook(Book book)
    : this._(
        book.id,
        WorkspaceKind.book,
        book.path,
        book.title,
        List.unmodifiable([book]),
      );
  Workspace.collection(String id, String name, Iterable<Book> books)
    : this._(id, WorkspaceKind.collection, '', name, List.unmodifiable(books));

  const Workspace._(this.id, this.kind, this.path, this.name, this.books);

  final String id, path, name;
  final WorkspaceKind kind;
  final List<Book> books;
  bool get isBook => kind == WorkspaceKind.book;
  bool get editable => kind == WorkspaceKind.collection;
}

final class RecentResource {
  RecentResource(Map value)
    : resourceId = value['resourceId'] as String,
      type = WorkspaceKind.values.byName(value['resourceKind'] as String),
      title = value['title'] as String,
      path = value['path'] as String? ?? '',
      opened = value['opened'] as int?;

  RecentResource.withTitle(RecentResource previous, this.title)
    : resourceId = previous.resourceId,
      type = previous.type,
      path = previous.path,
      opened = previous.opened;

  final String path, resourceId, title;
  final int? opened;
  final WorkspaceKind type;
  String get kind => type.name;
  String? get bookId => isBook ? resourceId : null;
  bool get isBook => type == WorkspaceKind.book;
}

final class CollectionSummary {
  const CollectionSummary(this.id, this.name, this.count);
  final String id, name;
  final int count;
}

final class PendingMove {
  const PendingMove({
    required this.id,
    required this.bookId,
    required this.source,
    required this.destination,
    required this.stage,
    this.stagePath,
    this.quarantine,
  });
  final String id, bookId, source, destination, stage;
  final String? stagePath, quarantine;
}

enum MoveStatus { unchanged, moved }

enum ImportStatus { added, included, cancelled, failed }

typedef ImportResult = ({
  String path,
  ImportStatus status,
  FailureKind? failure,
});
typedef CollectionImport = ({Workspace workspace, List<ImportResult> results});
typedef WorkspaceSnapshot = ({
  List<RecentResource> recent,
  List<CollectionSummary> collections,
  List<PendingMove> moves,
});

class WorkspaceException implements Exception, ClassifiedFailure {
  const WorkspaceException(this.kind, this.path, this.message, {this.bookId});
  @override
  final FailureKind kind;
  String get code => kind.name;
  final String path, message;
  final String? bookId;
  @override
  String toString() => '$message\n$path';
}
