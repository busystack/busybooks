part of '../library_store.dart';

final class LoadAnnotation extends StoreRequest<ReadingAnnotation> {
  const LoadAnnotation(this.id, {required this.bookId}) : super('annotation');
  final String id, bookId;
  @override
  ReadingAnnotation _run(_StoreSession store) =>
      ReadingAnnotation(store.db.ownedAnnotation(id, bookId));
}

final class LoadAnnotations extends StoreRequest<List<ReadingAnnotation>> {
  const LoadAnnotations(this.bookId) : super('annotations');
  final String bookId;
  @override
  List<ReadingAnnotation> _run(_StoreSession store) => List.unmodifiable(
    store.db.annotations(bookId).map(ReadingAnnotation.new),
  );
}

final class InsertAnnotation extends StoreRequest<void> {
  const InsertAnnotation(this.annotation)
    : super('putAnnotation', affectsSearch: true);
  final ReadingAnnotation annotation;
  @override
  void _run(_StoreSession store) {
    if (store.db.annotation(annotation.id) != null) {
      throw const FormatException(
        'Annotation already exists; use a conditional update',
      );
    }
    store.db.putAnnotation(annotation.toJson());
  }
}

final class UpdateAnnotation extends StoreRequest<ReadingAnnotation> {
  const UpdateAnnotation(this.id, this.edit, {required this.bookId})
    : super('updateAnnotation', affectsSearch: true);
  final String id, bookId;
  final AnnotationEdit edit;
  @override
  ReadingAnnotation _run(_StoreSession store) {
    final value = store.db.ownedAnnotation(id, bookId);
    switch (edit) {
      case NoteEdit(:final text):
        value['note'] = text;
      case ColorEdit(:final color):
        value['color'] = color.name;
    }
    store.db._validateOwnedAnnotation(value);
    final database = store.db.database;
    database.execute(
      "UPDATE records SET json=? WHERE id=? AND kind='annotation' AND book_id=?",
      [jsonEncode(value), id, bookId],
    );
    if (database.updatedRows != 1) {
      throw const FormatException('Unknown annotation for this book');
    }
    return ReadingAnnotation(value);
  }
}

final class DeleteAnnotation extends StoreRequest<void> {
  const DeleteAnnotation(this.id)
    : super('deleteAnnotation', affectsSearch: true);
  final String id;
  @override
  void _run(_StoreSession store) {
    store.db.database.execute('DELETE FROM records WHERE id=? AND kind=?', [
      id,
      'annotation',
    ]);
  }
}
