part of '../library_store.dart';

typedef RestoredPreferences = ({String? id, Map<String, dynamic> values});

final class _Transfers {
  _Transfers(this.store);
  final _StoreSession store;
  Database get database => store.db.database;
  String protectOriginalTarget(String target) {
    final identity = BookPathIdentity.resolve(target);
    if (store.publications.locationsFor(identity).isNotEmpty) {
      throw const FileSystemException(
        'An export or backup cannot overwrite a saved original book location',
      );
    }
    for (final row in database.select('SELECT json FROM move_operations')) {
      final operation = jsonDecode(row['json'] as String) as Map;
      for (final key in ['source', 'destination', 'stagePath', 'quarantine']) {
        final ownedPath = operation[key];
        if (ownedPath is String && _matchesLocation(identity, ownedPath)) {
          throw const FileSystemException(
            'An export or backup cannot overwrite a pending Move Book location',
          );
        }
      }
    }
    return identity.path;
  }

  String protectTransferTarget(String target) {
    final path = protectOriginalTarget(target);
    if (Platform.isIOS) {
      final directory = p.dirname(path);
      final staging = Directory(
        p.join(store.db.root, 'cache', 'reading-transfers'),
      ).resolveSymbolicLinksSync();
      if (p.dirname(directory) != staging ||
          !RegExp(r'^[0-9A-Fa-f-]{36}$').hasMatch(p.basename(directory)) ||
          !{'.md', '.busybooks'}.contains(p.extension(path))) {
        throw OperationFailure(
          'export',
          FailureKind.denied,
          'Invalid private transfer destination',
        );
      }
    }
    return path;
  }

  void publishRestore(List<Map<String, dynamic>> values) {
    for (final kind in [
      'book',
      'collection',
      'annotation',
      'location',
      'membership',
      'recent',
    ]) {
      for (final v in values.where((v) => v['kind'] == kind)) {
        switch (kind) {
          case 'book':
            database.execute(
              'UPDATE locations SET preferred=0 WHERE book_id=?',
              [v['id']],
            );
            store.db.putBook(v);
          case 'annotation':
            store.db.putAnnotation(v);
          case 'collection':
            database.execute(
              'INSERT INTO collections(id,name,created) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,created=excluded.created',
              [v['id'], v['name'], v['created']],
            );
          case 'membership':
            database.execute(
              'INSERT INTO memberships(collection_id,book_id,added) VALUES(?,?,?) ON CONFLICT(collection_id,book_id) DO UPDATE SET added=excluded.added',
              [v['collection_id'], v['book_id'], v['added']],
            );
          case 'location':
            database.execute(
              'INSERT INTO locations(book_id,path,status,verified,preferred) VALUES(?,?,?,?,?) ON CONFLICT(book_id,path) DO UPDATE SET status=excluded.status,verified=NULL,preferred=excluded.preferred',
              [v['book_id'], v['path'], 'unverified', null, v['preferred']],
            );
          case 'recent':
            database.execute(
              'INSERT INTO recent_resources(kind,resource_id,opened) VALUES(?,?,?) ON CONFLICT(kind,resource_id) DO UPDATE SET opened=excluded.opened',
              [v['resourceKind'], v['resource_id'], v['opened']],
            );
        }
      }
    }
  }

  Future<RestoredPreferences> restore(
    String source, {
    bool validateOnly = false,
  }) async {
    if (database.select('SELECT id FROM move_operations LIMIT 1').isNotEmpty) {
      throw const FormatException(
        'Resolve the pending Move Book operation before restoring reading data.',
      );
    }
    final input = InputFileStream(source);
    try {
      checkZipEntryCount(input);
      final directory = ZipDirectory()..read(input);
      validateZipDirectory(directory, maximumTotal: maximumBackupManifestBytes);
      if (directory.fileHeaders.length != 1 ||
          directory.fileHeaders.single.filename != 'manifest.json') {
        throw const FormatException(
          'Reading-data backups contain only a manifest, never book files',
        );
      }
      final entry = directory.fileHeaders.single;
      validateBackupResources(encodedBytes: entry.uncompressedSize);
      final manifest = jsonDecode(utf8.decode(readZipEntry(entry))) as Map;
      if (manifest['type'] != 'busybooks-reading-data' ||
          manifest['schema'] != readingBackupSchema ||
          manifest['records'] is! List ||
          manifest['preferences'] is! Map) {
        throw const FormatException('Unsupported reading-data backup');
      }
      final values = (manifest['records'] as List)
          .map((x) => (x as Map).cast<String, dynamic>())
          .toList();
      validateRestore(database, values);
      final preferences = normalizeAppPreferences(
        (manifest['preferences'] as Map).cast<String, dynamic>(),
      );
      if (store.cancelled) {
        throw OperationFailure(
          'restore',
          FailureKind.cancelled,
          'Restore cancelled',
        );
      }
      if (validateOnly) return (id: null, values: immutableJson(preferences));
      // A backup can be restored repeatedly, even with identical preferences.
      // Each publication must have its own identity, independent of the archive.
      final random = Random.secure();
      final pending = {
        ...preferences,
        '_restoreId': base64UrlEncode(
          List.generate(16, (_) => random.nextInt(256)),
        ),
      };
      store.db.transaction(() {
        publishRestore(values);
        database.execute(
          'INSERT OR REPLACE INTO metadata(key,json) VALUES(?,?)',
          ['restore-preferences', jsonEncode(pending)],
        );
      });
      return (
        id: pending['_restoreId'] as String,
        values: immutableJson(preferences),
      );
    } finally {
      await input.close();
    }
  }
}

final class ExportOriginal extends StoreRequest<void> {
  const ExportOriginal(
    this.id,
    this.path, {
    this.source,
    this.overwrite = false,
  }) : super('exportOriginal');
  final String id, path;
  final String? source;
  final bool overwrite;
  @override
  Future<void> _run(_StoreSession store) async {
    final protectOriginalTarget = store.transfers.protectOriginalTarget;
    final value =
        store.db.book(id) ?? (throw const FormatException('Unknown book'));
    final source = await store.publications.verifiedPath(value, this.source);
    final target = protectOriginalTarget(path);
    await const AtomicFileWriter().writeGenerated(
      target,
      (staged) async {
        final sink = staged.openWrite();
        try {
          await sink.addStream(File(source).openRead());
        } finally {
          await sink.close();
        }
        if ((await sha256.bind(staged.openRead()).first).toString() !=
            value['id']) {
          throw const FileSystemException(
            'Original book changed during export',
          );
        }
      },
      overwrite: overwrite,
      validateTarget: protectOriginalTarget,
    );
  }
}

final class ExportMarkdown extends StoreRequest<void> {
  const ExportMarkdown(this.id, this.path, {this.overwrite = false})
    : super('exportMarkdown');
  final String id, path;
  final bool overwrite;
  @override
  Future<void> _run(_StoreSession store) async {
    final protectTransferTarget = store.transfers.protectTransferTarget;
    final target = protectTransferTarget(path);
    final value =
        store.db.book(id) ?? (throw const FormatException('Unknown book'));
    final annotations = store.db.annotations(value['id'] as String)
      ..sort(compareAnnotationLocations);
    final output = StringBuffer('# ${value['title']}\n\n${value['author']}\n');
    for (final a in annotations) {
      final savedReference = a['reference'] as String? ?? '';
      final reference =
          savedReference.isNotEmpty &&
              !savedReference.contains('epubcfi(') &&
              !savedReference.startsWith('{')
          ? savedReference
          : a['anchor']['page'] is int
          ? 'Page ${(a['anchor']['page'] as int) + 1}'
          : a['anchor']['index'] is int
          ? 'Section ${(a['anchor']['index'] as int) + 1}'
          : 'Saved location';
      output.writeln(
        '\n## $reference${a['annotationKind'] == 'region' ? ' · Region' : ''}\n',
      );
      if (a['annotationKind'] == 'region') {
        final region = a['anchor']['region'] as List;
        final coordinates = switch (a['anchor']['kind']) {
          'pdf-region' => 'PDF region (page coordinates x/y/width/height)',
          'fixed-region' => 'EPUB region (intrinsic page x/y/width/height)',
          'illustration-region' =>
            'Illustration region (relative x/y/width/height)',
          _ => 'Image region (oriented page, relative x/y/width/height)',
        };
        output.writeln(
          '$coordinates: ${region.map((n) => (n as num).toStringAsFixed(6)).join(', ')}\n',
        );
      }
      final text = a['text'] as String? ?? '';
      if (text.isNotEmpty) {
        output.writeln(text.split('\n').map((line) => '> $line').join('\n'));
      }
      if ((a['note'] as String? ?? '').isNotEmpty) {
        output.writeln('\n${a['note']}');
      }
      output.writeln(
        '\n<!-- BusyBooks anchor: ${jsonEncode(a['anchor']).replaceAll('--', r'\u002d\u002d')} -->',
      );
    }
    await const AtomicFileWriter(privateIPadTransfer: true).writeBytes(
      target,
      utf8.encode(output.toString()),
      overwrite: overwrite,
      validateTarget: protectTransferTarget,
    );
  }
}

final class CreateBackup extends StoreRequest<void> {
  CreateBackup(
    this.path, {
    required Map<String, dynamic> preferences,
    this.overwrite = false,
  }) : preferences = immutableJson(preferences),
       super('backup');
  final String path;
  final Map<String, dynamic> preferences;
  final bool overwrite;
  @override
  Future<void> _run(_StoreSession store) async {
    final database = store.db.database;
    final protectTransferTarget = store.transfers.protectTransferTarget;
    final target = protectTransferTarget(path);
    // Serialized worker + a read transaction gives one logical snapshot.
    late Uint8List bytes;
    store.db.transaction(() {
      bytes = encodeBackupSnapshot(
        database,
        normalizeAppPreferences(preferences),
      );
    });
    await const AtomicFileWriter(privateIPadTransfer: true).writeGenerated(
      target,
      (staged) async {
        final encoder = ZipFileEncoder()
          ..create(
            staged.path,
            level: ZipFileEncoder.store,
            modified: DateTime.utc(2000),
          );
        try {
          encoder.addArchiveFile(
            ArchiveFile('manifest.json', bytes.length, bytes),
          );
        } finally {
          await encoder.close();
        }
      },
      overwrite: overwrite,
      validateTarget: protectTransferTarget,
    );
  }
}

final class RestoreBackup extends StoreRequest<RestoredPreferences> {
  const RestoreBackup(this.path) : super('restore');
  final String path;
  @override
  Future<RestoredPreferences> _run(_StoreSession store) {
    // Every restore attempt invalidates previously issued cursors.
    store.search.searchRestoreEpoch++;
    store.search.searchRevision++;
    return store.transfers.restore(path);
  }
}

final class ValidateBackup extends StoreRequest<void> {
  const ValidateBackup(this.path) : super('validateBackup');
  final String path;

  @override
  Future<void> _run(_StoreSession store) async {
    await store.transfers.restore(path, validateOnly: true);
  }
}

final class PendingPreferences extends StoreRequest<RestoredPreferences?> {
  const PendingPreferences() : super('pendingPreferences');
  @override
  RestoredPreferences? _run(_StoreSession store) {
    final rows = store.db.database.select(
      'SELECT json FROM metadata WHERE key=?',
      ['restore-preferences'],
    );
    if (rows.isEmpty) return null;
    final value = jsonDecode(rows.single['json'] as String) as Map;
    return (id: value['_restoreId'] as String?, values: immutableJson(value));
  }
}

final class AcknowledgePreferences extends StoreRequest<void> {
  const AcknowledgePreferences(this.id) : super('acknowledgePreferences');
  final String? id;
  @override
  void _run(_StoreSession store) {
    store.db.database.execute(
      r"DELETE FROM metadata WHERE key=? AND (? IS NULL OR json_extract(json, '$._restoreId')=?)",
      ['restore-preferences', id, id],
    );
  }
}
