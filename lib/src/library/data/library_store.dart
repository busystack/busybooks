import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../../annotations/domain/annotation_order.dart';
import '../../core/atomic_file_writer.dart';
import '../../core/operation_failure.dart' show ClassifiedFailure;
import '../../core/reading_preferences.dart';
import '../../import_export/data/archive_guard.dart';
import '../../search/saved_search.dart';
import '../../workspace/workspace_model.dart';
import '../domain/book.dart';
import '../domain/book_edit.dart';
import '../domain/book_format.dart';
import '../domain/immutable_json.dart';
import 'backup_snapshot.dart';
import 'book_inspection.dart';
import 'book_move.dart';
import 'book_paths.dart';
import 'cover_image.dart';
import 'fb2_book.dart';
import 'file_identity.dart';
import 'document_access.dart';
import 'ipad_files.dart';
import 'publication_cache.dart';
import 'publication_descriptor.dart';
import 'reading_backup.dart';
import 'reading_search.dart';
import 'record_validation.dart';
import 'region_preview.dart';

part 'worker/annotations.dart';
part 'worker/catalog.dart';
part 'worker/database.dart';
part 'worker/documents.dart';
part 'worker/locations.dart';
part 'worker/publications.dart';
part 'worker/reading.dart';
part 'worker/search.dart';
part 'worker/transfers.dart';
part 'worker/transport.dart';

/// A request defines its inputs, result type and handler together. Only this
/// library can add executable requests to the worker. The name is diagnostic.
sealed class StoreRequest<T> {
  const StoreRequest(this.name, {this.affectsSearch = false});
  final String name;
  final bool affectsSearch;
  FutureOr<T> _run(_StoreSession store);
}

abstract interface class ReadingDataStore {
  static Future<ReadingDataStore> open(
    String root, {
    DocumentAccess? documents,
  }) => _IsolateStore.open(root, documents);

  String get root;
  Stream<int> get changes;
  int get searchRevision;
  Stream<WorkspaceProgress> get progress;
  Future<T> execute<T>(StoreRequest<T> request);
  void cancel();
  Future<void> cancelPreparation();
  Future<void> cancelRecordSearch(String token);
  Future<void> close();
}

final class FlushStore extends StoreRequest<void> {
  const FlushStore() : super('flush');
  @override
  void _run(_StoreSession store) =>
      store.db.database.execute('PRAGMA wal_checkpoint(FULL)');
}

final class _CloseStore extends StoreRequest<void> {
  const _CloseStore() : super('close');
  @override
  Future<void> _run(_StoreSession store) async {
    await store.publications.clearInspection();
    await store.db.close();
  }
}

final class _StoreSession {
  _StoreSession(String root, this.replies, bool external)
    : db = _StoreDatabase(root) {
    documents = external ? _DocumentLocations(this) : null;
  }
  late final _DocumentLocations? documents;
  final _StoreDatabase db;
  final SendPort replies;
  late final transfers = _Transfers(this);
  late final catalog = _Catalog(this);
  late final publications = _Publications(this);
  late final search = _RecordSearch(db);

  StoreRequest<Object?>? current;
  bool cancelled = false;
  void progress(int done, int total, String name) =>
      replies.send(WorkspaceProgress(done: done, total: total, name: name));

  /// Only control signals bypass the serialized request queue. A query can be
  /// cancelled while queued, without cancelling an unrelated publication.
  void receive(Object? message) {
    switch (message) {
      case _Cancel():
        if (message == _Cancel.current ||
            current is PreparePublication ||
            current is OpenPath ||
            current is OpenMember ||
            current is RelocateBook) {
          cancelled = true;
          documents?.cancel();
        }
      case _CancelSearch(:final token):
        if (search.activeSearches.contains(token)) {
          search.cancelledSearches.add(token);
        }
      case _Job(:final request):
        if (request case SearchRecords(:final token?)) {
          search.activeSearches.add(token);
        }
        _tail = _tail.then((_) => _dispatch(message));
    }
  }

  Future<void> _tail = Future.value();
  Future<void> _dispatch(_Job job) async {
    final request = job.request;
    current = request;
    cancelled = false;
    Object? value;
    ClassifiedFailure? failure;
    try {
      final before = request.affectsSearch ? db.databaseChanges : null;
      try {
        value = await request._run(this);
      } finally {
        // Imports and moves can commit work even if a later step fails.
        if (before != null && db.databaseChanges != before) {
          search.searchRevision++;
        }
      }
    } catch (error) {
      failure = error is WorkspaceException
          ? error
          : _workerFailure(request.name, error);
    } finally {
      current = null;
    }
    replies.send(_Reply(job.id, search.searchRevision, value, failure));
  }
}

OperationFailure _workerFailure(String operation, Object error) {
  if (error is OperationFailure) return error;
  final code = switch (error) {
    SqliteException e => e.extendedResultCode,
    FileSystemException e => e.osError?.errorCode,
    _ => null,
  };
  final kind = error is SqliteException
      ? (error.resultCode == 13 ? FailureKind.diskFull : FailureKind.database)
      : FailureKind.classify(error);
  return OperationFailure(operation, kind, error.toString(), nativeCode: code);
}

String _placeholders(int count) => List.filled(count, '?').join(',');
