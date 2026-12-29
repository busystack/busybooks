part of '../library_store.dart';

final class _Catalog {
  _Catalog(this.store);
  final _StoreSession store;
  Database get database => store.db.database;
  List<CollectionSummary> collectionList() => database
      .select(
        'SELECT c.*,count(m.book_id) AS count FROM collections c LEFT JOIN memberships m ON m.collection_id=c.id GROUP BY c.id ORDER BY c.name COLLATE NOCASE,c.id',
      )
      .map(
        (r) => CollectionSummary(
          r['id'] as String,
          r['name'] as String,
          r['count'] as int,
        ),
      )
      .toList();
  // Both lists use the same deterministic fallback when no preferred copy
  // exists. The locations primary key starts with book_id.
  static const _firstPath = """COALESCE((SELECT path FROM locations
      WHERE book_id=b.id ORDER BY preferred DESC,verified DESC,path LIMIT 1), '')""";
  Iterable<RecentResource> recentList() => database
      .select("""
      SELECT 'recent:' || r.kind || ':' || r.resource_id AS id,
             r.resource_id AS resourceId, r.kind AS resourceKind, r.opened,
             CASE WHEN b.id IS NULL THEN c.name ELSE json_extract(b.json, '\$.title') END AS title,
             $_firstPath AS path
      FROM recent_resources r
      LEFT JOIN records b ON r.kind='book' AND b.kind='book' AND b.id=r.resource_id
      LEFT JOIN collections c ON r.kind='collection' AND c.id=r.resource_id
      WHERE b.id IS NOT NULL OR c.id IS NOT NULL
      ORDER BY r.opened DESC,r.kind,r.resource_id
    """)
      .map(RecentResource.new);

  Future<Workspace> openCollection(
    String id, {
    bool recordRecent = true,
  }) async {
    final rows = database.select('SELECT * FROM collections WHERE id=?', [id]);
    if (rows.isEmpty) {
      throw const FormatException('Collection no longer exists');
    }
    final books = <Book>[];
    // Opening a member loads its full publication metadata by ID.
    final members = database.prepare("""
        SELECT json_remove(b.json, '\$.outline', '\$.pageLabels') AS json,
               m.added, $_firstPath AS path FROM memberships m
        LEFT JOIN records b ON b.id=m.book_id AND b.kind='book'
        WHERE m.collection_id=? ORDER BY m.added,m.book_id
    """);
    try {
      final cursor = members.selectCursor([id]);
      while (cursor.moveNext()) {
        if (store.cancelled) {
          throw const WorkspaceException(
            FailureKind.cancelled,
            '',
            'Opening cancelled',
          );
        }
        final row = cursor.current;
        if (row['json'] == null) throw const FormatException('Unknown book');
        books.add(
          Book({
            ...jsonDecode(row['json'] as String) as Map<String, dynamic>,
            'path': row['path'],
            'status': 'unverified',
            'membershipOrder': row['added'],
          }),
        );
        if (books.length % 128 == 0) await Future<void>.delayed(Duration.zero);
      }
    } finally {
      members.close();
    }
    if (recordRecent) store.db.recent(WorkspaceKind.collection, id);
    return Workspace.collection(id, rows.single['name'] as String, books);
  }

  WorkspaceSnapshot snapshot() => (
    recent: List.unmodifiable(recentList()),
    collections: List.unmodifiable(collectionList()),
    moves: List.unmodifiable(
      database.select('SELECT json FROM move_operations').map((row) {
        final r = jsonDecode(row['json'] as String) as Map;
        return PendingMove(
          id: r['id'] as String,
          bookId: r['bookId'] as String,
          source: r['source'] as String,
          destination: r['destination'] as String,
          stage: r['stage'] as String,
          stagePath: r['stagePath'] as String?,
          quarantine: r['quarantine'] as String?,
        );
      }),
    ),
  );
}

final class LoadSnapshot extends StoreRequest<WorkspaceSnapshot> {
  const LoadSnapshot() : super('snapshot');
  @override
  WorkspaceSnapshot _run(_StoreSession store) => store.catalog.snapshot();
}

final class ListCollections extends StoreRequest<List<CollectionSummary>> {
  const ListCollections() : super('collections');
  @override
  List<CollectionSummary> _run(_StoreSession store) =>
      List.unmodifiable(store.catalog.collectionList());
}

final class RecordVisit extends StoreRequest<void> {
  const RecordVisit(this.kind, this.id) : super('recordVisit');
  final WorkspaceKind kind;
  final String id;
  @override
  void _run(_StoreSession store) => store.db.recent(kind, id);
}

final class ForgetRecent extends StoreRequest<void> {
  const ForgetRecent(this.kind, this.id) : super('forgetRecent');
  final WorkspaceKind kind;
  final String id;
  @override
  void _run(_StoreSession store) => store.db.database.execute(
    'DELETE FROM recent_resources WHERE kind=? AND resource_id=?',
    [kind.name, id],
  );
}

final class OpenCollection extends StoreRequest<Workspace> {
  const OpenCollection(this.id, {this.recordRecent = true})
    : super('openCollection');
  final String id;
  final bool recordRecent;
  @override
  Future<Workspace> _run(_StoreSession store) =>
      store.catalog.openCollection(id, recordRecent: recordRecent);
}

final class CreateCollection extends StoreRequest<Workspace> {
  const CreateCollection(this.title, {this.recordRecent = true})
    : super('createCollection', affectsSearch: true);
  final String title;
  final bool recordRecent;
  @override
  Future<Workspace> _run(_StoreSession store) {
    final database = store.db.database;
    checkCollectionName(title);
    final id =
        'collection:${List.generate(16, (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    database.execute('INSERT INTO collections(id,name,created) VALUES(?,?,?)', [
      id,
      title.trim(),
      DateTime.now().millisecondsSinceEpoch,
    ]);
    return store.catalog.openCollection(id, recordRecent: recordRecent);
  }
}

final class RenameCollection extends StoreRequest<Workspace> {
  const RenameCollection(this.id, this.title)
    : super('renameCollection', affectsSearch: true);
  final String id, title;
  @override
  Future<Workspace> _run(_StoreSession store) {
    final database = store.db.database;
    checkCollectionName(title);
    database.execute('UPDATE collections SET name=? WHERE id=?', [
      title.trim(),
      id,
    ]);
    return store.catalog.openCollection(id, recordRecent: false);
  }
}

final class DeleteCollection extends StoreRequest<void> {
  const DeleteCollection(this.id)
    : super('deleteCollection', affectsSearch: true);
  final String id;
  @override
  void _run(_StoreSession store) {
    final database = store.db.database;
    store.db.transaction(() {
      database.execute(
        'DELETE FROM recent_resources WHERE kind=? AND resource_id=?',
        ['collection', id],
      );
      database.execute('DELETE FROM collections WHERE id=?', [id]);
    });
  }
}

final class AddBooks extends StoreRequest<CollectionImport> {
  AddBooks(
    this.collectionId,
    Iterable<String> paths, {
    this.documents = const {},
  }) : paths = List.unmodifiable(paths),
       super('addBooks', affectsSearch: true);
  final String collectionId;
  final List<String> paths;
  final Map<String, DocumentGrant> documents;
  @override
  Future<CollectionImport> _run(_StoreSession store) async {
    final database = store.db.database;
    if (database.select('SELECT id FROM collections WHERE id=?', [
      collectionId,
    ]).isEmpty) {
      throw const FormatException('Unknown collection');
    }
    final results = <ImportResult>[];
    for (final (index, path) in paths.indexed) {
      if (store.cancelled) {
        results.add((
          path: path,
          status: ImportStatus.cancelled,
          failure: null,
        ));
        continue;
      }
      store.progress(index, paths.length, p.basename(path));
      try {
        final value = await store.publications.openBook(
          path,
          document: documents[path],
        );
        database.execute(
          'INSERT OR IGNORE INTO memberships(collection_id,book_id,added) VALUES(?,?,?)',
          [collectionId, value.id, DateTime.now().microsecondsSinceEpoch],
        );
        results.add((
          path: path,
          status: database.updatedRows == 0
              ? ImportStatus.included
              : ImportStatus.added,
          failure: null,
        ));
      } catch (error) {
        results.add((
          path: path,
          status: store.cancelled
              ? ImportStatus.cancelled
              : ImportStatus.failed,
          failure: store.cancelled ? null : _workerFailure(name, error).kind,
        ));
      }
    }
    // A cancellation must still publish the memberships committed so far.
    store.cancelled = false;
    return (
      workspace: await store.catalog.openCollection(
        collectionId,
        recordRecent: false,
      ),
      results: List<ImportResult>.unmodifiable(results),
    );
  }
}

final class RemoveBook extends StoreRequest<Workspace> {
  const RemoveBook(this.collectionId, this.bookId)
    : super('removeBook', affectsSearch: true);
  final String collectionId, bookId;
  @override
  Future<Workspace> _run(_StoreSession store) {
    store.db.database.execute(
      'DELETE FROM memberships WHERE collection_id=? AND book_id=?',
      [collectionId, bookId],
    );
    return store.catalog.openCollection(collectionId, recordRecent: false);
  }
}
