part of '../library_store.dart';

// These checks deliberately stay synchronous. AtomicFileWriter invokes the
// same guard immediately before its native publication, after generation and
// all asynchronous destination queries have completed.
bool _matchesLocation(BookPathIdentity identity, String savedPath) {
  if (!isNativeAbsoluteReference(savedPath)) return false;
  try {
    return identity.sameLocation(BookPathIdentity.resolve(savedPath));
  } on FileSystemException {
    // An unavailable foreign drive cannot alias an accessible destination.
    // Exact saved locations remain protected even while inaccessible.
    return identity.path == savedPath;
  }
}

final class RelocateBook extends StoreRequest<Book> {
  const RelocateBook(this.id, this.path, {this.document})
    : super('relocate', affectsSearch: true);
  final String id, path;
  final DocumentGrant? document;
  @override
  Future<Book> _run(_StoreSession store) async {
    if (store.db.book(id) == null) throw const FormatException('Unknown book');
    return store.publications.openBook(path, expected: id, document: document);
  }
}

final class MoveBook extends StoreRequest<MoveStatus> {
  const MoveBook(this.id, this.source, this.destination)
    : super('moveBook', affectsSearch: true);
  final String id, source, destination;
  @override
  Future<MoveStatus> _run(_StoreSession store) async {
    final database = store.db.database;
    final sourceIdentity = BookPathIdentity.resolve(this.source);
    final targetIdentity = BookPathIdentity.resolve(destination);
    final source = sourceIdentity.path, target = targetIdentity.path;
    final selectedLocations = store.publications.locationsFor(
      sourceIdentity,
      bookId: id,
    );
    if (store.db.book(id) == null || selectedLocations.isEmpty) {
      throw const FormatException('Unknown selected book location');
    }
    final journal = database
        .select('SELECT json FROM move_operations')
        .map(
          (r) =>
              (jsonDecode(r['json'] as String) as Map).cast<String, dynamic>(),
        )
        .where(
          (r) =>
              r['bookId'] == id &&
              _matchesLocation(sourceIdentity, r['source'] as String) &&
              _matchesLocation(targetIdentity, r['destination'] as String),
        )
        .firstOrNull;
    final result = await BookMoveService(
      report: (done, total) => store.progress(done, total, p.basename(source)),
      record: (entry) {
        if (entry['stage'] == 'complete') {
          database.execute('DELETE FROM move_operations WHERE id=?', [
            entry['id'],
          ]);
        } else {
          database.execute(
            'INSERT INTO move_operations(id,json) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET json=excluded.json',
            [entry['id'], jsonEncode(entry)],
          );
        }
      },
      completed: (bookId, oldPath, newPath) {
        store.db.transaction(() {
          final value = store.db.book(bookId)!;
          value['paths'] = [
            ...(value['paths'] as List).where(
              (path) =>
                  !_matchesLocation(sourceIdentity, path as String) &&
                  !_matchesLocation(targetIdentity, path),
            ),
            newPath,
          ];
          store.db.putBook(value);
          database.execute('UPDATE locations SET preferred=0 WHERE book_id=?', [
            bookId,
          ]);
          database.execute(
            'INSERT INTO locations(book_id,path,status,verified,preferred) VALUES(?,?,?,?,1) ON CONFLICT(book_id,path) DO UPDATE SET status=excluded.status,verified=excluded.verified,preferred=1',
            [
              bookId,
              newPath,
              'available',
              DateTime.now().millisecondsSinceEpoch,
            ],
          );
          for (final row in selectedLocations) {
            database.execute(
              'UPDATE locations SET status=? WHERE book_id=? AND path=?',
              ['unverified', bookId, row['path']],
            );
          }
        });
      },
      cancelled: () => store.cancelled,
    ).move(id, source, target, recovery: journal);
    if (result['status'] == 'moved') {
      for (final row in selectedLocations) {
        database.execute('DELETE FROM locations WHERE book_id=? AND path=?', [
          id,
          row['path'],
        ]);
      }
    }
    return MoveStatus.values.byName(result['status'] as String);
  }
}

final class DismissMove extends StoreRequest<void> {
  const DismissMove(this.moveId) : super('dismissMove', affectsSearch: true);
  final String moveId;
  @override
  Future<void> _run(_StoreSession store) async {
    final database = store.db.database;
    final rows = database.select(
      'SELECT json FROM move_operations WHERE id=?',
      [moveId],
    );
    if (rows.isEmpty) return;
    final entry = (jsonDecode(rows.single['json'] as String) as Map)
        .cast<String, dynamic>();
    final id = entry['bookId'] as String;
    var verified = false;
    for (final path in {
      entry['source'],
      entry['destination'],
      ...(store.db.book(id)?['paths'] as List? ?? []),
    }) {
      if (await File(path as String).exists() &&
          await contentHash(path) == id) {
        await store.publications.openBook(path, expected: id);
        verified = true;
      }
    }
    if (!verified) {
      throw const FileSystemException(
        'No verified original is accessible. Retry recovery before dismissing it.',
      );
    }
    final staged = File(entry['stagePath'] as String);
    if (await staged.exists() &&
        entry['stageInstance'] == fileInstance(staged.path)) {
      await staged.delete();
      syncDirectory(p.dirname(staged.path));
    }
    // Keep both physical originals (and any quarantined original) by explicit
    // user choice. A replaced staging path is also preserved.
    database.execute('DELETE FROM move_operations WHERE id=?', [moveId]);
    return;
  }
}
