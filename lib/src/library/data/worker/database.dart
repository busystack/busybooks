part of '../library_store.dart';

enum _RecordKind { book, annotation }

/// Owns the profile lock, schema, transactions and validated JSON rows.
final class _StoreDatabase {
  _StoreDatabase(this.root);
  final String root;
  late final Database database;
  RandomAccessFile? lock;
  int get databaseChanges =>
      database.select('SELECT total_changes() AS n').single['n'] as int;
  Future<void> initialize(_DocumentLocations? documents) async {
    for (final name in ['reading-data.sqlite', '.reading-data-lock']) {
      if (await FileSystemEntity.isLink(p.join(root, name))) {
        throw const FileSystemException(
          'Reading data must not be a symbolic link',
        );
      }
    }
    lock = await File(p.join(root, '.reading-data-lock'))
        .open(mode: FileMode.append);
    await lock!.lock(FileLock.exclusive);
    if (Platform.isIOS) {
      final cache = p.join(root, 'cache');
      await prepareIPadCache(cache);
      // Transfers can contain private notes even when not published in Files.
      // No transfer is active while the worker opens the profile at launch.
      final transfers = p.join(cache, 'reading-transfers');
      if (await FileSystemEntity.isLink(transfers)) {
        throw const FileSystemException('Reading transfers must not be a link');
      }
      final directory = Directory(transfers);
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    // The profile lock makes these interrupted staging resources exclusively
    // owned by this worker. Never follow links while cleaning them up.
    for (final kind in [
      if (documents != null) 'documents',
      'epub',
      'pdf-v1',
      'fb2-v1',
      'fb2-v2',
      'comic-v1',
      'comic-v2',
    ]) {
      final parent = Directory(p.join(root, 'cache', kind));
      if (await FileSystemEntity.isLink(p.join(root, 'cache')) ||
          await FileSystemEntity.isLink(parent.path)) {
        throw const FileSystemException(
          'Publication cache must not be a symbolic link',
        );
      }
      if (await parent.exists()) {
        await for (final entry in parent.list(followLinks: false)) {
          if (entry is Directory &&
              p.basename(entry.path).startsWith('.busybooks-')) {
            await entry.delete(recursive: true);
          }
        }
      }
    }
    database = sqlite3.open(p.join(root, 'reading-data.sqlite'));
    try {
      _initializeSchema();
      documents?.initialize();
    } catch (_) {
      database.close();
      rethrow;
    }
  }

  void _initializeSchema() {
    final schema =
        database.select('PRAGMA user_version').single.values.single as int;
    if (schema != 0 && schema != 1 && schema != 2) {
      throw const FormatException('Unsupported reading data version');
    }
    database.execute(
      'PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000;',
    );
    if (database.select('PRAGMA foreign_keys').single.values.single != 1) {
      throw StateError('SQLite foreign key enforcement is unavailable');
    }
    database.execute('''
      CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY,json TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS records(id TEXT PRIMARY KEY,kind TEXT NOT NULL,book_id TEXT,json TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS records_kind ON records(kind);
      CREATE INDEX IF NOT EXISTS annotations_book ON records(book_id,kind);
      CREATE TABLE IF NOT EXISTS collections(id TEXT PRIMARY KEY,name TEXT NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 256),created INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS memberships(collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,book_id TEXT NOT NULL REFERENCES records(id),added INTEGER NOT NULL,PRIMARY KEY(collection_id,book_id));
      CREATE INDEX IF NOT EXISTS memberships_book ON memberships(book_id,collection_id);
      CREATE INDEX IF NOT EXISTS memberships_order ON memberships(collection_id,added);
      CREATE TABLE IF NOT EXISTS locations(book_id TEXT NOT NULL REFERENCES records(id),path TEXT NOT NULL,status TEXT NOT NULL CHECK(status IN ('available','unverified','missing','denied','changed')),verified INTEGER,preferred INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(book_id,path));
      CREATE INDEX IF NOT EXISTS locations_path ON locations(path);
      CREATE UNIQUE INDEX IF NOT EXISTS locations_preferred ON locations(book_id) WHERE preferred=1;
      CREATE TABLE IF NOT EXISTS recent_resources(kind TEXT NOT NULL CHECK(kind IN ('book','collection')),resource_id TEXT NOT NULL,opened INTEGER NOT NULL,PRIMARY KEY(kind,resource_id));
      CREATE TABLE IF NOT EXISTS move_operations(id TEXT PRIMARY KEY,json TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS recent_opened ON recent_resources(opened DESC);
      CREATE TRIGGER IF NOT EXISTS record_kind_immutable BEFORE UPDATE OF kind ON records WHEN old.kind != new.kind BEGIN SELECT RAISE(ABORT,'Entity kind cannot change'); END;
      CREATE TRIGGER IF NOT EXISTS annotation_book_insert BEFORE INSERT ON records WHEN new.kind='annotation' AND NOT EXISTS(SELECT 1 FROM records WHERE id=new.book_id AND kind='book') BEGIN SELECT RAISE(ABORT,'Annotation book absent'); END;
      CREATE TRIGGER IF NOT EXISTS annotation_book_update BEFORE UPDATE ON records WHEN new.kind='annotation' AND NOT EXISTS(SELECT 1 FROM records WHERE id=new.book_id AND kind='book') BEGIN SELECT RAISE(ABORT,'Annotation book absent'); END;
      CREATE TRIGGER IF NOT EXISTS recent_target BEFORE INSERT ON recent_resources WHEN (new.kind='book' AND NOT EXISTS(SELECT 1 FROM records WHERE id=new.resource_id AND kind='book')) OR (new.kind='collection' AND NOT EXISTS(SELECT 1 FROM collections WHERE id=new.resource_id)) BEGIN SELECT RAISE(ABORT,'Recent resource absent'); END;
      CREATE TRIGGER IF NOT EXISTS membership_book BEFORE INSERT ON memberships WHEN NOT EXISTS(SELECT 1 FROM records WHERE id=new.book_id AND kind='book') BEGIN SELECT RAISE(ABORT,'Membership book absent'); END;
      CREATE TRIGGER IF NOT EXISTS location_book BEFORE INSERT ON locations WHEN NOT EXISTS(SELECT 1 FROM records WHERE id=new.book_id AND kind='book') BEGIN SELECT RAISE(ABORT,'Location book absent'); END;
    ''');
    if (schema < 2) {
      transaction(() {
        for (final b in _legacyRows('book')) {
          for (final path in b['paths'] as List? ?? []) {
            database.execute(
              'INSERT OR IGNORE INTO locations(book_id,path,status) VALUES(?,?,?)',
              [b['id'], path, 'unverified'],
            );
          }
        }
        for (final r in _legacyRows('recent')) {
          if (r['resourceKind'] == 'book' &&
              book(r['bookId']?.toString() ?? '') != null) {
            database.execute(
              'INSERT INTO recent_resources(kind,resource_id,opened) VALUES(?,?,?) ON CONFLICT(kind,resource_id) DO UPDATE SET opened=max(opened,excluded.opened)',
              ['book', r['bookId'], r['opened']],
            );
          }
        }
        // Former filesystem definitions remain inert in the old records. No
        // manifest is consulted or converted, and no external file is touched.
        database.execute('PRAGMA user_version=2');
      });
    }
    _repairStoredComicPoints();
  }

  // Earlier version-1 comic validation accepted an unused PDF `point` field.
  // Repair only persisted records, under the profile lock and before reads,
  // edits or backup. Incoming records still use the strict validators unchanged.
  void _repairStoredComicPoints() {
    transaction(() {
      var after = 0;
      while (true) {
        // String predicates only prefilter candidates, independent of JSON
        // whitespace. Typed checks below decide whether a repair is safe.
        final rows = database.select(
          '''SELECT rowid,id,kind,book_id,json FROM records
             WHERE rowid>? AND kind IN ('book','annotation')
               AND instr(json,'"point"')>0 AND instr(json,'"comic"')>0
             ORDER BY rowid LIMIT 32''',
          [after],
        );
        if (rows.isEmpty) break;
        after = rows.last['rowid'] as int;
        for (final row in rows) {
          Map<String, dynamic> value;
          try {
            final decoded = jsonDecode(row['json'] as String);
            if (decoded is! Map || decoded['id'] != row['id']) continue;
            value = decoded.cast<String, dynamic>();
            final parent = row['kind'] == 'book'
                ? value
                : book(row['book_id'] as String);
            if (parent == null ||
                parent['format'] is! String ||
                !isComicFormat(parent['format'] as String)) {
              continue;
            }
            var changed = false;
            void repairAnchor(Map target) {
              final anchor = target['anchor'];
              if (anchor is Map &&
                  anchor['kind'] == 'comic' &&
                  anchor['version'] == 1 &&
                  anchor['format'] == parent['format'] &&
                  anchor.containsKey('point')) {
                target['anchor'] = {...anchor}..remove('point');
                changed = true;
              }
            }

            repairAnchor(value);
            if (row['kind'] == 'book' && value['outline'] is List) {
              value['outline'] = (value['outline'] as List).map((entry) {
                if (entry is! Map) return entry;
                final copy = {...entry};
                repairAnchor(copy);
                return copy;
              }).toList();
            }
            if (!changed) continue;
            if (row['kind'] == 'book') {
              validateBook(value);
            } else {
              if (value['bookId'] != row['book_id']) continue;
              validateAnnotation(value, parent);
            }
          } on FormatException {
            // Removing an ignored field cannot repair invalid image identity,
            // geometry or other data. Preserve such records without guessing.
            continue;
          }
          database.execute('UPDATE records SET json=? WHERE rowid=?', [
            jsonEncode(value),
            row['rowid'],
          ]);
        }
      }
    });
  }

  Iterable<Map<String, dynamic>> _legacyRows(String kind) => database
      .select('SELECT json FROM records WHERE kind=? ORDER BY rowid', [kind])
      .map(_decodeRow);

  Map<String, dynamic> _decodeRow(Row row) =>
      jsonDecode(row['json'] as String) as Map<String, dynamic>;

  Map<String, dynamic>? _record(String id, _RecordKind kind) {
    final row = database.select(
      'SELECT json FROM records WHERE id=? AND kind=?',
      [id, kind.name],
    ).firstOrNull;
    return row == null ? null : _decodeRow(row);
  }

  Map<String, dynamic>? book(String id) => _record(id, _RecordKind.book);
  Map<String, dynamic>? annotation(String id) =>
      _record(id, _RecordKind.annotation);

  List<Map<String, dynamic>> annotations(String id) => database
      .select(
        "SELECT json FROM records WHERE kind='annotation' AND book_id=?",
        [id],
      )
      .map(_decodeRow)
      .toList();

  Map<String, dynamic> ownedAnnotation(String id, String bookId) {
    final row = annotation(id);
    if (row == null || row['bookId'] != bookId) {
      throw const FormatException('Unknown annotation for this book');
    }
    return row;
  }

  void _validateOwnedAnnotation(Map<String, dynamic> value) {
    final parent = database
        .select(
          r"""SELECT json_extract(json, '$.id') AS id, json_extract(json, '$.format') AS format
          FROM records WHERE id=? AND kind='book'""",
          [value['bookId']],
        )
        .firstOrNull;
    if (parent == null) throw const FormatException('Unknown annotation book');
    validateAnnotation(value, parent);
  }

  void putBook(Map<String, dynamic> value) => _put(value, _RecordKind.book);
  void putAnnotation(Map<String, dynamic> value) =>
      _put(value, _RecordKind.annotation);

  void _put(Map<String, dynamic> value, _RecordKind kind) {
    final existing = database.select(
      'SELECT kind,book_id FROM records WHERE id=?',
      [value['id']],
    );
    if (existing.isNotEmpty &&
        (existing.single['kind'] != kind.name ||
            (kind == _RecordKind.annotation &&
                existing.single['book_id'] != value['bookId']))) {
      throw const FormatException('Conflicting entity identity');
    }
    switch (kind) {
      case _RecordKind.book:
        validateBook(value);
      case _RecordKind.annotation:
        _validateOwnedAnnotation(value);
    }
    database.execute(
      'INSERT INTO records(id,kind,book_id,json) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET book_id=excluded.book_id,json=excluded.json',
      [
        value['id'],
        kind.name,
        value['bookId'],
        jsonEncode({...value, 'kind': kind.name}),
      ],
    );
  }

  void transaction(void Function() body) {
    database.execute('BEGIN IMMEDIATE');
    try {
      body();
      database.execute('COMMIT');
    } catch (_) {
      database.execute('ROLLBACK');
      rethrow;
    }
  }

  void recent(WorkspaceKind kind, String id) => database.execute(
    'INSERT INTO recent_resources(kind,resource_id,opened) VALUES(?,?,?) ON CONFLICT(kind,resource_id) DO UPDATE SET opened=excluded.opened',
    [kind.name, id, DateTime.now().millisecondsSinceEpoch],
  );

  Future<void> close() async {
    database.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    database.close();
    await lock?.unlock();
    await lock?.close();
  }
}
