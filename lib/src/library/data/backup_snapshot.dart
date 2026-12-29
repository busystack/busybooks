import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../../core/reading_preferences.dart';
import 'reading_backup.dart';
import 'record_validation.dart';

/// Called inside the worker transaction. The encoder stops the SQLite cursor
/// as soon as the manifest exceeds the restore limit.
Uint8List encodeBackupSnapshot(
  Database database,
  Map<String, dynamic> preferences,
) {
  final count =
      database.select("""
    SELECT (SELECT count(*) FROM records WHERE kind IN ('book','annotation'))
      + (SELECT count(*) FROM collections)
      + (SELECT count(*) FROM memberships)
      + (SELECT count(*) FROM locations)
      + (SELECT count(*) FROM recent_resources) AS n
  """).single['n']
          as int;
  validateBackupResources(recordCount: count);

  final encoder = ReadingBackupEncoder();
  final index = _BackupIndex();
  void stream(String query, Map<String, dynamic> Function(Row) decode) {
    final statement = database.prepare(query);
    try {
      final cursor = statement.selectCursor();
      while (cursor.moveNext()) {
        final value = decode(cursor.current);
        index.register(value);
        index.validate(value);
        encoder.add(value);
      }
    } finally {
      statement.close();
    }
  }

  Map<String, dynamic> record(Row row) {
    final value = jsonDecode(row['json'] as String) as Map<String, dynamic>;
    if (value['id'] != row['id'] ||
        value['kind'] != row['kind'] ||
        row['kind'] == 'annotation' && value['bookId'] != row['book_id']) {
      invalid('conflicting entity identity');
    }
    return value;
  }

  // Historical edited covers predate the independent coverEdited flag.
  // SQLite omits only regenerable images before copying any row into Dart.
  stream(r"""SELECT id,kind,book_id,
    CASE WHEN json_type(json, '$.coverEdited')='true' OR
      (json_extract(json, '$.coverEdited') IS NULL AND json_type(json, '$.metadataEdited')='true')
      THEN json ELSE json_remove(json, '$.cover') END AS json
    FROM records WHERE kind='book' ORDER BY rowid""", record);
  stream(
    "SELECT id,kind,book_id,json FROM records WHERE kind='annotation' ORDER BY rowid",
    record,
  );
  stream('SELECT * FROM collections', (r) => {...r, 'kind': 'collection'});
  stream('SELECT * FROM memberships', (r) => {...r, 'kind': 'membership'});
  stream(
    'SELECT book_id,path,status,verified,preferred FROM locations',
    (r) => {...r, 'kind': 'location'},
  );
  stream(
    'SELECT * FROM recent_resources',
    (r) => {...r, 'resourceKind': r['kind'], 'kind': 'recent'},
  );
  index.finish();
  return encoder.finish(preferences);
}

void validateRestore(Database database, List<Map<String, dynamic>> values) {
  validateBackupResources(recordCount: values.length);
  final index = _BackupIndex();
  // Restores accept unordered manifests. Register every entity before
  // checking relationships and conflicts with the local library.
  for (final v in values) {
    index.register(v);
    if (const {'book', 'annotation', 'collection'}.contains(v['kind'])) {
      final existing = database.select(
        'SELECT kind,book_id FROM records WHERE id=?',
        [v['id']],
      );
      if (existing.isNotEmpty &&
          (existing.single['kind'] != v['kind'] ||
              (v['kind'] == 'annotation' &&
                  existing.single['book_id'] != v['bookId']))) {
        invalid('conflicting entity identity');
      }
    }
  }
  values.forEach(index.validate);
  index.finish();
}

/// Only identities, formats and location references survive a record. Large
/// notes, outlines and user-edited covers can be released immediately.
final class _BackupIndex {
  final books = <String, Map>{},
      collections = <String>{},
      ids = <String>{},
      relationships = <String>{};

  void register(Map<String, dynamic> v) {
    if (['book', 'annotation', 'collection'].contains(v['kind'])) {
      if (v['id'] is! String || !ids.add(v['id'])) {
        invalid('duplicate entity identity');
      }
    }
    if (v['kind'] == 'book') {
      validateBook(v);
      books[v['id'] as String] = {
        'id': v['id'],
        'format': v['format'],
        'paths': v['paths'],
      };
    }
    if (v['kind'] == 'collection') {
      if (v['id'] is! String || !collectionIdentity.hasMatch(v['id'])) {
        invalid('collection identity');
      }
      checkCollectionName(v['name']);
      if (v['created'] is! int || v['created'] < 0) {
        invalid('collection date');
      }
      collections.add(v['id']);
    }
  }

  void validate(Map<String, dynamic> v) {
    switch (v['kind']) {
      case 'book':
        if (v['appearance'] != null) {
          v['appearance'] = ReadingProfile.forFormat(v['format'] as String?)
              .normalize(v['appearance']);
        }
      case 'annotation':
        final parent = books[v['bookId']];
        if (parent == null) invalid('dangling annotation');
        validateAnnotation(v, parent);
      case 'collection':
        break;
      case 'membership':
        if (!collections.contains(v['collection_id']) ||
            !books.containsKey(v['book_id']) ||
            v['added'] is! int ||
            v['added'] < 0 ||
            !relationships.add(
              'member:${v['collection_id']}:${v['book_id']}',
            )) {
          invalid('membership');
        }
      case 'location':
        if (!books.containsKey(v['book_id'])) invalid('dangling location');
        validatePath(v['path']);
        if (!relationships.add('location:${v['book_id']}:${v['path']}') ||
            (v['preferred'] == 1 &&
                !relationships.add('preferred:${v['book_id']}')) ||
            ![
              'available',
              'unverified',
              'missing',
              'denied',
              'changed',
            ].contains(v['status']) ||
            ![0, 1].contains(v['preferred']) ||
            (v['verified'] != null &&
                (v['verified'] is! int || v['verified'] < 0))) {
          invalid('location');
        }
      case 'recent':
        if (v['opened'] is! int || v['opened'] < 0) invalid('recent date');
        final kind = v['resourceKind'];
        if (!(kind == 'book' && books.containsKey(v['resource_id']) ||
                kind == 'collection' &&
                    collections.contains(v['resource_id'])) ||
            !relationships.add('recent:$kind:${v['resource_id']}')) {
          invalid('recent identity');
        }
      default:
        invalid('entity kind');
    }
  }

  void finish() {
    for (final b in books.values) {
      for (final path in b['paths'] as List) {
        if (!relationships.contains('location:${b['id']}:$path')) {
          invalid('book location reference');
        }
      }
    }
  }
}
