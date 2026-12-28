// Real SQLite worker + disposable originals. No native-rendering claims.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Future<Map<String, dynamic>> runFileWorkspaceScenario() async {
  final owned = await Directory.systemTemp.createTemp('busybooks-db-model-');
  ReadingDataStore? store, restored;
  var checks = 0;
  void check(bool value, String message) {
    if (!value) throw StateError(message);
    checks++;
  }

  Future<void> rejects(
    Future<dynamic> Function() action,
    String message,
  ) async {
    try {
      await action();
    } catch (_) {
      checks++;
      return;
    }
    throw StateError(message);
  }

  Future<File> fixture(String name, String dir) async {
    final file = File(p.join(owned.path, dir, name));
    await file.parent.create(recursive: true);
    return File('test/fixtures/$name').copy(file.path);
  }

  try {
    final epub = await fixture('reflowable.epub', 'originals-a'),
        pdf = await fixture('text.pdf', 'originals-b');
    final epubBytes = await epub.readAsBytes(),
        pdfBytes = await pdf.readAsBytes();
    final oldManifest = File(p.join(epub.parent.path, '.busybooks.json'));
    await oldManifest.writeAsString('preserve user data, never parse');
    store = await ReadingDataStore.open(p.join(owned.path, 'profile'));
    final first = await store.execute(OpenPath(epub.path));
    final id = first.books.single.id;
    final pdfOpen = await store.execute(OpenPath(pdf.path));
    final pdfId = pdfOpen.books.single.id;
    check(id == sha256.convert(epubBytes).toString(), 'SHA-256 identity');
    check(pdfId == sha256.convert(pdfBytes).toString(), 'PDF SHA-256');
    check(
      !await Directory(p.join(owned.path, 'profile', 'books')).exists(),
      'no managed copies',
    );
    await rejects(
      () => store!.execute(OpenPath(epub.parent.path)),
      'directories unsupported',
    );
    await rejects(
      () => store!.execute(OpenPath(oldManifest.path)),
      'manifests unsupported',
    );
    check(
      await oldManifest.readAsString() == 'preserve user data, never parse',
      'old manifest untouched',
    );
    final a = await store.execute(CreateCollection('Research'));
    final b = await store.execute(CreateCollection('Research'));
    final aId = a.id, bId = b.id;
    check(aId != bId, 'same names do not merge');
    check(a.path.isEmpty, 'collections have no filesystem identity');
    check(a.books.isEmpty, 'empty collection');
    final added = await store.execute(
      AddBooks(aId, [
        epub.path,
        p.join(owned.path, 'bad.pdf'),
        pdf.path,
        epub.path,
      ]),
    );
    check(
      added.results.where((r) => r.status.name == 'failed').length == 1,
      'per-file failures isolated',
    );
    check(added.workspace.books.length == 2, 'unique content membership');
    await store.execute(AddBooks(bId, [epub.path]));
    final anchor = {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0};
    await store.execute(
      SaveReading.position(id, ReadingPosition(anchor: anchor, progress: .4)),
    );
    await store.execute(UpdateBook(id, BookAppearance({'size': 22})));
    final annotation = <String, dynamic>{
      'id': 'annotation-fixture-1',
      'bookId': id,
      'annotationKind': 'highlight',
      'anchor': anchor,
      'text': 'Original quotation',
      'note': 'Private\nmultiline note',
      'reference': 'Chapter 1',
      'color': 'yellow',
      'created': 1,
    };
    await store.execute(InsertAnnotation(ReadingAnnotation(annotation)));
    final bookmark = {
      ...annotation,
      'id': 'annotation-fixture-2',
      'annotationKind': 'bookmark',
      'text': '',
      'note': 'Bookmark note',
    };
    await store.execute(InsertAnnotation(ReadingAnnotation(bookmark)));
    check(
      (await store.execute(LoadAnnotations(id))).length == 2,
      'shared annotation records',
    );
    check(
      (await store.execute(LoadAnnotations(pdfId))).isEmpty,
      'book-scoped query',
    );
    await rejects(
      () => store!.execute(
        InsertAnnotation(ReadingAnnotation({...annotation, 'id': id})),
      ),
      'annotation cannot replace a book',
    );
    await rejects(
      () => store!.execute(
        InsertAnnotation(
          ReadingAnnotation({
            ...annotation,
            'anchor': {'page': 0},
          }),
        ),
      ),
      'format-specific anchors',
    );
    await rejects(
      () => store!.execute(
        InsertAnnotation(
          ReadingAnnotation({...annotation, 'annotationKind': 'standalone'}),
        ),
      ),
      'annotation types',
    );
    await rejects(
      () => store!.execute(
        InsertAnnotation(
          ReadingAnnotation({...annotation, 'color': 'invalid'}),
        ),
      ),
      'palette validation',
    );
    await store.execute(RenameCollection(aId, 'Renamed'));
    final renamed = await store.execute(OpenCollection(aId));
    check(
      renamed.id == aId && renamed.name == 'Renamed',
      'rename keeps identity',
    );
    check(
      renamed.books.first.progress == .4,
      'shared reading state in collection',
    );
    final copy = await epub.copy(p.join(owned.path, 'same.epub'));
    final same = await store.execute(OpenPath(copy.path));
    check(same.books.single.id == id, 'identical content shares identity');
    await store.execute(AddBooks(aId, [copy.path]));
    check(
      ((await store.execute(OpenCollection(aId))).books).length == 2,
      'copies do not duplicate membership',
    );
    final recent = (await store.execute(const LoadSnapshot())).recent;
    check(
      recent.where((r) => r.kind == 'book' && r.resourceId == id).length == 1,
      'one book Recent across paths/collections',
    );
    check(
      recent.any(
        (r) =>
            r.kind == 'collection' &&
            r.resourceId == aId &&
            r.title == 'Renamed',
      ),
      'recent rename updates',
    );
    await store.execute(ForgetRecent(WorkspaceKind.collection, bId));
    check(
      (await store.execute(const ListCollections())).length == 2,
      'chooser includes nonrecent collections',
    );
    await store.execute(RemoveBook(aId, id));
    check(
      ((await store.execute(OpenCollection(bId))).books).length == 1,
      'other membership survives',
    );
    check(
      (await store.execute(LoadAnnotations(id))).length == 2,
      'removal keeps annotations',
    );
    await store.execute(DeleteCollection(aId));
    check(
      (await store.execute(const ListCollections())).length == 1,
      'delete collection',
    );
    check(
      (await store.execute(LoadAnnotations(id))).length == 2,
      'collection deletion keeps reading data',
    );
    check(
      await epub.readAsBytes().then(
        (b) => sha256.convert(b) == sha256.convert(epubBytes),
      ),
      'original unchanged',
    );
    await store.execute(RelocateBook(id, epub.path));
    await rejects(
      () => store!.execute(RelocateBook(id, pdf.path)),
      'wrong replacement rejected',
    );
    final moved = await epub.rename(p.join(owned.path, 'external.epub'));
    await copy.delete();
    check(
      (await store.execute(LoadBook(id))).source.status.name == 'missing',
      'missing original retained',
    );
    check(
      (await store.execute(LoadAnnotations(id))).length == 2,
      'missing original Notebook query',
    );
    await store.execute(
      UpdateAnnotation(
        annotation['id'],
        NoteEdit('Edited while missing'),
        bookId: id,
      ),
    );
    final md = p.join(owned.path, 'notebook.md');
    await store.execute(ExportMarkdown(id, md, overwrite: false));
    final markdown = await File(md).readAsString();
    check(
      markdown.contains('Edited while missing') &&
          markdown.contains('Original quotation'),
      'missing original Markdown export',
    );
    check(
      !markdown.contains('> Bookmark note'),
      'no fabricated bookmark quotation',
    );
    await rejects(
      () => store!.execute(
        CreateBackup(epub.path, preferences: {}, overwrite: true),
      ),
      'backup cannot write to a missing saved original location',
    );
    check(
      !await File(epub.path).exists(),
      'missing original is not recreated by backup',
    );
    final beforeEdit = await store.execute(LoadBook(id));
    final ownedCover = beforeEdit.cover;
    await store.execute(
      UpdateBook(
        id,
        BookProperties(
          title: beforeEdit.title,
          author: beforeEdit.author,
          series: beforeEdit.series,
          seriesOrder: beforeEdit.seriesOrder,
          cover: ownedCover,
          coverEdited: true,
        ),
      ),
    );
    final backup = p.join(owned.path, 'reading.busybooks');
    await store.execute(
      CreateBackup(backup, preferences: {'theme': 'dark'}, overwrite: false),
    );
    final zip = ZipDecoder().decodeBytes(await File(backup).readAsBytes());
    check(
      zip.files.length == 1 && zip.files.single.name == 'manifest.json',
      'data-only archive',
    );
    final manifest = jsonDecode(utf8.decode(zip.files.single.content)) as Map;
    check(manifest['schema'] == 3, 'changed backup schema');
    final records = manifest['records'] as List;
    check(
      records.singleWhere(
            (r) => r['kind'] == 'book' && r['id'] == id,
          )['cover'] ==
          ownedCover,
      'edited cover metadata is backed up without originals',
    );
    check(
      !records.any((r) => ['definition', 'move'].contains(r['kind'])),
      'no old definitions or executable recovery',
    );
    check(
      records.any((r) => r['kind'] == 'collection' && r['id'] == bId),
      'collection IDs in backup',
    );
    check(
      records.any((r) => r['kind'] == 'membership' && r['book_id'] == id),
      'membership in backup',
    );
    restored = await ReadingDataStore.open(p.join(owned.path, 'restored'));
    await restored.execute(RestoreBackup(backup));
    check(
      (await restored.execute(LoadAnnotations(id))).length == 2,
      'annotations restored without originals',
    );
    check(
      (await restored.execute(const ListCollections())).single.id == bId,
      'collection identity restored',
    );
    check(
      (await restored.execute(const PendingPreferences()))!.values['theme'] ==
          'dark',
      'settings replay recorded',
    );
    await restored.execute(const AcknowledgePreferences(null));
    check(
      await restored.execute(const PendingPreferences()) == null,
      'settings replay acknowledgement',
    );
    await restored.execute(AddBooks(bId, [pdf.path]));
    await restored.execute(RestoreBackup(backup));
    check(
      ((await restored.execute(OpenCollection(bId))).books).length == 2,
      'logical restore preserves unrelated existing memberships',
    );
    final reconnected = await restored.execute(RelocateBook(id, moved.path));
    check(
      reconnected.id == id &&
          await FileSystemEntity.identical(reconnected.path, moved.path),
      'Locate exact content',
    );
    check(
      await FileSystemEntity.identical(
        ((await restored.execute(
          OpenCollection(bId),
        )).books).singleWhere((b) => b.id == id).path,
        moved.path,
      ),
      'Locate updates all collections',
    );
    final originalBefore = await moved.readAsBytes();
    for (final change in <Map<String, dynamic>>[
      {'cover': 42},
      {'cover': 'https://example.invalid/cover.png'},
      {'cover': 'data:image/png;base64,AAAA'},
      {'read': 'yesterday'},
      {'read': -1},
      {'read': 1.5},
      {'read': 8640000000000001},
      {'added': 'yesterday'},
      {'added': -1},
      {'added': 8640000000000001},
      {
        'appearance': {'size': 'large'},
      },
    ]) {
      final values = jsonDecode(jsonEncode(records)) as List;
      (values.firstWhere((r) => r['kind'] == 'book') as Map).addAll(change);
      final encoded = utf8.encode(
        jsonEncode({
          ...manifest,
          'records': values,
          'preferences': {'theme': 'dark'},
        }),
      );
      final archive = Archive()
        ..addFile(ArchiveFile('manifest.json', encoded.length, encoded));
      final path = p.join(owned.path, 'invalid-book.busybooks');
      await File(path).writeAsBytes(ZipEncoder().encode(archive));
      // A valid archive is already pending settings replay. Failed validation
      // must preserve every table and this pending acknowledgement together.
      final before = await readingDataDigest(restored);
      await rejects(
        () => restored!.execute(RestoreBackup(path)),
        'malformed book metadata rejected',
      );
      check(
        await readingDataDigest(restored) == before,
        'failed book validation leaves every entity and pending settings replay unchanged',
      );
    }
    for (final mutate in <void Function(List)>[
      (v) => v.add({...annotation, 'id': id, 'kind': 'annotation'}),
      (v) => v.add({
        'kind': 'membership',
        'collection_id': bId,
        'book_id': 'b' * 64,
        'added': 1,
      }),
      (v) => v.add(<String, dynamic>{
        ...(records.firstWhere((r) => r['kind'] == 'membership') as Map)
            .cast<String, dynamic>(),
      }),
      (v) => v.add({
        ...annotation,
        'kind': 'annotation',
        'id': 'annotation-bad',
        'anchor': {'cfi': 'raw'},
      }),
      (v) => v.add({
        ...annotation,
        'kind': 'annotation',
        'id': 'annotation-bad',
        'color': 'raw',
      }),
      (v) => v.add({
        ...annotation,
        'kind': 'annotation',
        'id': 'annotation-bad',
        'bookId': pdfId,
        'anchor': {
          'page': 0,
          'point': ['not finite', 0],
        },
      }),
    ]) {
      final values = jsonDecode(jsonEncode(records)) as List;
      try {
        mutate(values);
        final encoded = utf8.encode(
          jsonEncode({...manifest, 'records': values}),
        );
        final archive = Archive()
          ..addFile(ArchiveFile('manifest.json', encoded.length, encoded));
        final path = p.join(owned.path, 'invalid.busybooks');
        await File(path).writeAsBytes(ZipEncoder().encode(archive));
        await rejects(
          () => restored!.execute(RestoreBackup(path)),
          'unsafe restore rejected',
        );
      } on JsonUnsupportedObjectError {
        checks++;
      }
    }
    check(
      (await restored.execute(LoadAnnotations(id))).length == 2,
      'failed restore publishes nothing',
    );
    check(
      sha256.convert(await moved.readAsBytes()) ==
          sha256.convert(originalBefore),
      'restore leaves original bytes untouched',
    );
    final target = p.join(owned.path, 'move-destination.epub');
    await restored.execute(MoveBook(id, moved.path, target));
    check(
      !await moved.exists() && await File(target).exists(),
      'same-volume source removed',
    );
    check(
      await File(target)
          .readAsBytes()
          .then((b) => sha256.convert(b).toString() == id),
      'move destination verified',
    );
    check(
      await FileSystemEntity.identical(
        (await restored.execute(LoadBook(id))).path,
        target,
      ),
      'move location committed',
    );
    check(
      ((await restored.execute(const LoadSnapshot())).moves).isEmpty,
      'completed journal retired',
    );
    await rejects(
      () => restored!.execute(MoveBook(id, target, pdf.path)),
      'move no clobber',
    );
    check(
      (await File(pdf.path).readAsBytes()).length == pdfBytes.length,
      'collision preserves destination',
    );
    final noop = await restored.execute(MoveBook(id, target, target));
    check(noop.name == 'unchanged', 'same-path no-op');
    await store.close();
    store = await ReadingDataStore.open(p.join(owned.path, 'profile'));
    check(
      (await store.execute(const ListCollections())).single.id == bId,
      'database collections survive restart',
    );
    check(
      (await store.execute(LoadAnnotations(id))).length == 2,
      'notes survive restart',
    );
    return {
      'status': 'passed',
      'checks': checks,
      'scope': 'real SQLite, original files, database collections, typed restoration and safe same-volume moves; no native rendering',
    };
  } finally {
    await store?.close();
    await restored?.close();
    await owned.delete(recursive: true);
  }
}

Future<String> readingDataDigest(ReadingDataStore store) async {
  await store.execute(const FlushStore());
  final db = sqlite3.open(p.join(store.root, 'reading-data.sqlite'));
  try {
    db.execute('PRAGMA foreign_keys=ON');
    if (db.select('PRAGMA foreign_keys').single.values.single != 1) {
      throw StateError('Foreign keys unavailable');
    }
    db.execute('BEGIN');
    final values = [
      for (final table in [
        'records',
        'collections',
        'memberships',
        'locations',
        'recent_resources',
        'metadata',
      ])
        db
            .select('SELECT * FROM $table ORDER BY rowid')
            .map((row) => row.values.toList())
            .toList(),
    ];
    db.execute('COMMIT');
    return sha256.convert(utf8.encode(jsonEncode(values))).toString();
  } finally {
    db.close();
  }
}
