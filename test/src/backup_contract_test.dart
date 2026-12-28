import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/backup_snapshot.dart';
import 'package:busybooks/src/library/data/cover_image.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/data/reading_backup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../support/backup_contract_scenario.dart';

void main() {
  test('snapshot excludes regenerable covers larger in total than the manifest limit', () async {
    final parent = Platform.environment['BUSYBOOKS_BACKUP_FIXTURE_PARENT'];
    final root =
        await (parent == null ? Directory.systemTemp : Directory(parent))
            .createTemp('busybooks-cover-backup-');
    addTearDown(() => root.delete(recursive: true));
    final store = await ReadingDataStore.open(root.path);
    await store.close();
    final db = sqlite3.open(p.join(root.path, 'reading-data.sqlite'));
    addTearDown(db.close);
    final cover = libraryCover(
      utf8.encode('<svg><desc>${'x' * 120000}</desc></svg>'),
      'image/svg+xml',
    )!;
    final copies = maximumBackupManifestBytes ~/ cover.length + 1;
    final insert = db.prepare(
      "INSERT INTO records(id,kind,json) VALUES(?,'book',?)",
    );
    addTearDown(insert.close);
    db.execute('BEGIN');
    for (var index = 0; index < copies + 2; index++) {
      final id = index.toRadixString(16).padLeft(64, '0');
      insert.execute([
        id,
        jsonEncode({
          'id': id,
          'kind': 'book',
          'format': 'pdf',
          'title': 'Book $index',
          'author': '',
          'paths': [],
          'state': 'unread',
          'cover': cover,
          'metadataEdited': true,
          // Explicitly regenerated, explicitly edited, then a legacy edit.
          if (index <= copies) 'coverEdited': index == copies,
        }),
      ]);
    }
    final bytes = encodeBackupSnapshot(db, {});
    db.execute('ROLLBACK');
    expect(bytes.length, lessThan(1024 * 1024));
    final rows = (jsonDecode(utf8.decode(bytes))['records'] as List)
        .cast<Map>();
    expect(rows, hasLength(copies + 2));
    expect(rows.take(copies).every((r) => !r.containsKey('cover')), isTrue);
    expect(rows.skip(copies).map((r) => r['cover']), [cover, cover]);
  });

  test('backup writer and restore share combined-record and encoded-byte boundaries', () async {
    final result = await runBackupContractScenario();
    expect(result['status'], 'passed');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
