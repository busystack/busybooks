part of '../library_store.dart';

final class _StageDocument {
  const _StageDocument(this.grant, this.directory, this.reply);
  final DocumentGrant grant;
  final String directory;
  final SendPort reply;

  Future<void> run(DocumentAccess documents) async {
    try {
      reply.send(await documents.stage(grant, directory));
    } catch (error) {
      // Never send channel arguments or a provider's diagnostic across this boundary.
      reply.send(FailureKind.classify(error));
    }
  }
}

final class _CancelDocument {
  const _CancelDocument(this.directory);
  final String directory;
}

/// Installed only when the app has a Files broker. The extra table has no
/// effect on schema-2 readers, logical backups or desktop paths.
final class _DocumentLocations {
  _DocumentLocations(this.session);
  final _StoreSession session;
  _StoreDatabase get db => session.db;
  String? _active;

  void initialize() => db.transaction(() {
    db.database.execute('''
      CREATE TABLE IF NOT EXISTS document_authorizations(
        book_id TEXT NOT NULL, path TEXT NOT NULL,
        bookmark BLOB NOT NULL CHECK(typeof(bookmark)='blob' AND length(bookmark) BETWEEN 1 AND 1048576),
        PRIMARY KEY(book_id,path),
        FOREIGN KEY(book_id,path) REFERENCES locations(book_id,path) ON DELETE CASCADE)
    ''');
  });

  void save(String id, DocumentGrant grant, String? resolvedFrom) {
    // Retain location history, but a bookmark that followed a move should
    // never be tried again under its obsolete name. Independent grants stay.
    if (resolvedFrom != null && resolvedFrom != grant.path) {
      db.database.execute(
        'DELETE FROM document_authorizations WHERE book_id=? AND path=?',
        [id, resolvedFrom],
      );
      db.database.execute(
        "UPDATE locations SET status='unverified' WHERE book_id=? AND path=?",
        [id, resolvedFrom],
      );
    }
    db.database.execute(
      '''
      INSERT INTO document_authorizations(book_id,path,bookmark) VALUES(?,?,?)
      ON CONFLICT(book_id,path) DO UPDATE SET bookmark=excluded.bookmark
    ''',
      [id, grant.path, grant.bookmark],
    );
  }

  void cancel() {
    if (_active case final directory?) {
      session.replies.send(_CancelDocument(directory));
    }
  }

  Iterable<DocumentGrant> _known(String id, String path) sync* {
    final rows = db.database.select(
      '''
      SELECT a.path,a.bookmark FROM document_authorizations a
      JOIN locations l USING(book_id,path) WHERE a.book_id=?
      ORDER BY l.preferred DESC,(a.path=?) DESC,l.verified DESC,a.path
    ''',
      [id, path],
    );
    for (final row in rows) {
      yield DocumentGrant(row['path'] as String, row['bookmark'] as Uint8List);
    }
  }

  Future<T> withSource<T>(
    String path,
    String? expected,
    DocumentGrant? selected,
    Future<T> Function(DocumentRead, String, String) inspect,
  ) async {
    final grants = selected != null
        ? [selected]
        : expected != null
        ? _known(expected, path)
        : const <DocumentGrant>[];
    WorkspaceException? failure;
    for (final grant in grants) {
      try {
        return await _stage(grant, expected, inspect);
      } on WorkspaceException catch (error) {
        if (selected != null ||
            !const {
              FailureKind.missing,
              FailureKind.denied,
              FailureKind.changed,
              FailureKind.storage,
            }.contains(error.kind)) {
          rethrow;
        }
        if (failure == null || error.kind == FailureKind.changed) {
          failure = error;
        }
      }
    }
    throw failure ??
        WorkspaceException(
          FailureKind.denied,
          path,
          'Locate the original in Files',
          bookId: expected,
        );
  }

  Future<T> _stage<T>(
    DocumentGrant grant,
    String? expected,
    Future<T> Function(DocumentRead, String, String) inspect,
  ) async {
    WorkspaceException fail(FailureKind kind) => WorkspaceException(
      kind,
      grant.path,
      'Cannot open document',
      bookId: expected,
    );
    if (session.cancelled) throw fail(FailureKind.cancelled);
    final parent = Directory(p.join(db.root, 'cache', 'documents'));
    if (await FileSystemEntity.isLink(parent.path) ||
        await FileSystemEntity.isLink(parent.parent.path)) {
      throw fail(FailureKind.denied);
    }
    await parent.create(recursive: true);
    final directory = await parent.createTemp('.busybooks-source-');
    final port = ReceivePort();
    try {
      if (session.cancelled) throw fail(FailureKind.cancelled);
      _active = directory.path;
      session.replies.send(
        _StageDocument(grant, directory.path, port.sendPort),
      );
      final result = await port.first;
      _active = null;
      if (session.cancelled) throw fail(FailureKind.cancelled);
      if (result is FailureKind) throw fail(result);
      final read = result as DocumentRead;
      final name = p.posix.basename(read.grant.path);
      if (bookFormatForPath(name) == null || bookFormatForPath(name) == 'cbr') {
        throw fail(FailureKind.unsupported);
      }
      try {
        return await inspect(read, p.join(directory.path, name), grant.path);
      } on WorkspaceException catch (error) {
        throw WorkspaceException(
          error.kind,
          read.grant.path,
          'Document validation failed',
          bookId: error.bookId,
        );
      }
    } finally {
      _active = null;
      port.close();
      await directory.delete(recursive: true);
    }
  }
}
