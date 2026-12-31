import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/backup_snapshot.dart';
import 'package:busybooks/src/library/data/document_access.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/data/publication_descriptor.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:crypto/crypto.dart';
import 'package:busybooks/src/platform/ipad_documents.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

final class _Provider implements DocumentAccess {
  final started = Completer<String>();
  final stop = Completer<String>();
  bool delay = false;
  FailureKind? failure;
  String fixture = 'text.pdf';
  String? resolved;
  bool substitute = false;
  final requests = <DocumentGrant>[];
  @override
  Future<DocumentRead> stage(DocumentGrant grant, String directory) async {
    requests.add(grant);
    final path = resolved ?? grant.path;
    final file = File(p.join(directory, p.basename(path)));
    await file.writeAsBytes([0]);
    if (!started.isCompleted) started.complete(directory);
    if (delay) {
      expect(await stop.future, directory);
      throw OperationFailure('cancel', FailureKind.cancelled, 'Stopped');
    }
    if (failure case final kind?) {
      throw OperationFailure('stage', kind, 'Unavailable');
    }
    final bytes = await File('test/fixtures/$fixture').readAsBytes();
    await file.writeAsBytes(bytes);
    return (
      grant: DocumentGrant(
        path,
        Uint8List.fromList([grant.bookmark.first + 1]),
      ),
      digest: substitute ? 'b' * 64 : sha256.convert(bytes).toString(),
    );
  }

  @override
  Future<void> cancel(String directory) async => stop.complete(directory);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('private transfer staging is cleaned after picker cancellation and disk failures', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('io.busystack.busybooks/documents');
    final parent = await Directory.systemTemp.createTemp(
      'busybooks-transfer-test-',
    );
    addTearDown(() => parent.delete(recursive: true));
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'transferDirectory':
          return (await parent.createTemp()).path;
        case 'importBackup':
          return null;
        case 'exportReadingData':
          throw PlatformException(code: 'diskFull');
      }
      fail('Unexpected method ${call.method}');
    });
    final files = IPadDocuments.instance;
    expect(await files.transfer(files.importBackup), isNull);
    expect(parent.listSync(), isEmpty);
    await expectLater(
      files.transfer((directory) async {
        final file = await File(p.join(directory, 'BusyBooks.busybooks'))
            .writeAsString('data');
        return files.exportReadingData(file.path);
      }),
      throwsA(
        isA<OperationFailure>().having(
          (error) => error.kind,
          'kind',
          FailureKind.diskFull,
        ),
      ),
    );
    expect(parent.listSync(), isEmpty);
  });

  late Directory root;
  late _Provider provider;
  late ReadingDataStore store;
  const path = '/Files/Fixture.pdf';
  final doc = DocumentGrant(path, Uint8List.fromList([7]));
  final id = 'a' * 64;
  String dbPath() => p.join(root.path, 'reading-data.sqlite');
  void checkEmpty() {
    expect(
      Directory(p.join(root.path, 'cache', 'documents')).listSync(),
      isEmpty,
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('busybooks-document-');
    provider = _Provider();
    final original = await ReadingDataStore.open(root.path);
    await original.execute(const CreateCollection('Retained'));
    await original.close();
    final db = sqlite3.open(dbPath());
    try {
      expect(db.userVersion, 2);
      expect(
        db.select(
          "SELECT name FROM sqlite_master WHERE name='document_authorizations'",
        ),
        isEmpty,
      );
      db.execute("INSERT INTO records(id,kind,json) VALUES(?,'book',?)", [
        id,
        jsonEncode({
          'id': id,
          'kind': 'book',
          'format': 'pdf',
          'title': 'Fixture',
          'author': '',
          'state': 'reading',
          'paths': [path],
          'progress': 0.25,
          'anchor': {'page': 1},
        }),
      ]);
      db.execute(
        "INSERT INTO locations(book_id,path,status,preferred) VALUES(?,?,'available',1)",
        [id, path],
      );
      db.execute('INSERT INTO memberships SELECT id,?,1 FROM collections', [
        id,
      ]);
    } finally {
      db.close();
    }
    store = await ReadingDataStore.open(root.path, documents: provider);
  });
  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });
  test('additive schema-2 extension preserves records, excludes grants from backups', () async {
    await expectLater(
      store.execute(OpenMember(id, path)),
      throwsA(
        isA<WorkspaceException>().having(
          (e) => e.kind,
          'access',
          FailureKind.denied,
        ),
      ),
    );
    expect(provider.requests, isEmpty);
    final db = sqlite3.open(dbPath());
    try {
      expect(db.userVersion, 2);
      final before = encodeBackupSnapshot(db, {});
      db.execute('PRAGMA foreign_keys=ON');
      db.execute('INSERT INTO document_authorizations VALUES(?,?,?)', [
        id,
        path,
        doc.bookmark,
      ]);
      expect(
        () => db.execute('INSERT INTO document_authorizations VALUES(?,?,?)', [
          id,
          '/other.pdf',
          doc.bookmark,
        ]),
        throwsA(isA<SqliteException>()),
      );
      expect(encodeBackupSnapshot(db, {}), before);
      expect(db.select('PRAGMA integrity_check').single.values.single, 'ok');
      expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    } finally {
      db.close();
    }
    await store.close();
    store = await ReadingDataStore.open(root.path, documents: provider);
    final recent = (await store.execute(const LoadSnapshot())).recent.single;
    final collection = await store.execute(OpenCollection(recent.resourceId));
    expect(collection.books.single.progress, .25);
    provider.failure = FailureKind.denied;
    await expectLater(
      store.execute(OpenMember(id, path)),
      throwsA(
        isA<WorkspaceException>().having(
          (e) => e.kind,
          'revoked',
          FailureKind.denied,
        ),
      ),
    );
    expect(provider.requests.single.bookmark, [7]);
    checkEmpty();
  });
  test(
    'provider cancellation waits for acknowledgement and removes partial bytes',
    () async {
      provider.delay = true;
      final attempt = store.execute(OpenPath(path, document: doc));
      final directory = await provider.started.future;
      expect(Directory(directory).existsSync(), isTrue);
      store.cancel();
      await expectLater(
        attempt,
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.kind,
            'cancel',
            FailureKind.cancelled,
          ),
        ),
      );
      expect(Directory(directory).existsSync(), isFalse);
      expect(
        (await store.execute(const LoadSnapshot())).recent.single.isBook,
        isFalse,
      );
      checkEmpty();
    },
  );
  test('reopening a locked profile removes only interrupted staging', () async {
    await store.close();
    final parent = Directory(p.join(root.path, 'cache', 'documents'));
    final old = await Directory(p.join(parent.path, '.busybooks-source-old'))
        .create(recursive: true);
    await File(p.join(old.path, 'partial')).writeAsBytes([1]);
    final other = await File(p.join(parent.path, 'other')).writeAsBytes([2]);
    store = await ReadingDataStore.open(root.path, documents: provider);
    expect(old.existsSync(), isFalse);
    expect(other.readAsBytesSync(), [2]);
  });
  test('authorization requires a file location and bounded bookmark', () {
    for (final value in ['relative.pdf', '/directory/', '/zero\x00.pdf']) {
      expect(() => DocumentGrant(value, doc.bookmark), throwsFormatException);
    }
    for (final value in [Uint8List(0), Uint8List((1 << 20) + 1)]) {
      expect(() => DocumentGrant(path, value), throwsFormatException);
    }
  });
  test('only private rendering inputs reach the native reader', () {
    final descriptor = PreparedPublication(
      path: path,
      publicationPath: '/cache/publication.pdf',
      cacheDirectory: '/cache',
      sourceInstance: 'local',
      sourceSize: 1,
      sourceModified: 0,
      sourceChanged: 0,
      document: doc,
    );
    expect(descriptor.toJson().containsKey('path'), isFalse);
    expect(descriptor.toJson().containsKey('document'), isFalse);
    expect(jsonEncode(descriptor.toJson()), isNot(contains(path)));
  });
  if (Platform.isLinux || Platform.isWindows) {
    test(
      'different bytes after a coordinated read cannot create an authorization',
      () async {
        provider.substitute = true;
        await expectLater(
          store.execute(OpenPath(path, document: doc, acceptChanged: true)),
          throwsA(
            isA<WorkspaceException>().having(
              (e) => e.kind,
              'hash mismatch',
              FailureKind.changed,
            ),
          ),
        );
        final db = sqlite3.open(dbPath());
        try {
          expect(
            db.select('SELECT book_id FROM document_authorizations'),
            isEmpty,
          );
          expect(db.select('SELECT id FROM records').single['id'], id);
        } finally {
          db.close();
        }
        checkEmpty();
      },
    );
    test('real inspection refreshes moved grants and rejects substitution or wrong Locate', () async {
      final opened = await store.execute(
        OpenPath(path, document: doc, acceptChanged: true),
      );
      final book = opened.books.single;
      expect(book.path, path);
      final moved = provider.resolved = '/Files/Renamed.pdf';
      await store.close();
      store = await ReadingDataStore.open(root.path, documents: provider);
      final again = await store.execute(OpenMember(book.id, path));
      expect(again.path, moved);
      expect(provider.requests.last.bookmark, [8]);
      final descriptor = await store.execute(
        PreparePublication(book.id, moved),
      );
      expect(descriptor.path, moved);
      expect(provider.requests.last.bookmark, [9]);
      expect(await File(descriptor.publicationPath).exists(), isTrue);
      provider.fixture = 'image-only.pdf';
      for (final operation in [
        OpenMember(book.id, moved),
        RelocateBook(book.id, path, document: doc),
      ]) {
        await expectLater(
          store.execute(operation),
          throwsA(
            isA<WorkspaceException>().having(
              (e) => e.kind,
              'wrong identity',
              FailureKind.changed,
            ),
          ),
        );
      }
      provider.failure = FailureKind.missing;
      await expectLater(
        store.execute(PreparePublication(book.id, moved)),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.kind,
            'no cache fallback',
            FailureKind.missing,
          ),
        ),
      );
      final db = sqlite3.open(dbPath());
      try {
        expect(
          db.select(
            'SELECT path FROM document_authorizations WHERE book_id=?',
            [book.id],
          ).single['path'],
          moved,
        );
        expect(
          db.select(
            'SELECT path FROM locations WHERE book_id=? AND preferred=1',
            [book.id],
          ).single['path'],
          moved,
        );
        expect(
          db
              .select(
                "SELECT count(*) FROM records WHERE json LIKE '%.busybooks-%'",
              )
              .single
              .values
              .single,
          0,
        );
      } finally {
        db.close();
      }
      checkEmpty();
    });
  }
}
