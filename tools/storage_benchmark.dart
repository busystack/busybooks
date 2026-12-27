import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/data/reading_operations.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/workspace/workspace_service.dart';
import 'package:path/path.dart' as p;

Future<void> main() async {
  final profile = await Directory.systemTemp.createTemp('busybooks-benchmark-');
  ReadingDataStore? store;
  final metrics = <String, Object>{
    'scope': 'Original-file inspection and reading data. Timings exclude native rendering and Flutter frames.',
  };
  try {
    final timer = Stopwatch()..start();
    store = await ReadingDataStore.open(profile.path);
    metrics['newProfileOpenMs'] = timer.elapsedMicroseconds / 1000;
    final names = [
      'long.epub',
      'long.pdf',
      'reflowable.epub',
      'fixed-layout.epub',
      'text.pdf',
      'image-only.pdf',
    ];
    final fixtures = names
        .map(
          (name) =>
              File(p.join(Directory.current.path, 'test', 'fixtures', name)),
        )
        .toList();
    metrics['fixtures'] = {
      for (final file in fixtures) p.basename(file.path): await file.length(),
    };
    timer.reset();
    for (final file in fixtures) {
      await store.execute(OpenPath(file.path));
    }
    metrics['batchOpenMetadataMs'] = timer.elapsedMicroseconds / 1000;
    timer.reset();
    final snapshot = await store.execute(const LoadSnapshot());
    metrics['snapshotMs'] = timer.elapsedMicroseconds / 1000;
    final bookId = snapshot.recent
        .firstWhere((r) => r.kind == 'book' && r.path.endsWith('text.pdf'))
        .resourceId;
    final samples = await _positionTimings(store, bookId);
    metrics['positionCommits'] = samples;
    metrics['positionCommitMedianMs'] = samples.first['medianMs']!;
    metrics['positionCommitP95Ms'] = samples.first['p95Ms']!;
    await store.close();
    timer.reset();
    store = await ReadingDataStore.open(profile.path);
    await store.execute(const LoadSnapshot());
    metrics['resumeStoreAndSnapshotMs'] = timer.elapsedMicroseconds / 1000;
    timer.reset();
    await store.execute(
      CreateBackup(
        p.join(profile.path, 'reading-data.busybooks'),
        preferences: {'theme': 'system'},
        overwrite: false,
      ),
    );
    metrics['backupMs'] = timer.elapsedMicroseconds / 1000;
    stdout.writeln(jsonEncode({'status': 'passed', 'metrics': metrics}));
  } finally {
    await store?.close();
    await profile.delete(recursive: true);
  }
}

/// Compare identical typed commits with and without large publication metadata.
/// Generate the metadata outside the timed section in this disposable profile.
Future<List<Map<String, Object>>> _positionTimings(
  ReadingDataStore store,
  String id,
) async {
  final service = WorkspaceService(store);
  final cover = (await store.coverFromFile(
    p.absolute('assets/branding/busybooks_logo.png'),
  ))!;
  final outline = List.generate(
    2500,
    (i) => {'id': 'i$i', 'depth': 0, 'label': 'Chapter $i', 'href': '0'},
  );
  const runs = 30;
  final results = <Map<String, Object>>[];
  for (var round = 1; round <= 2; round++) {
    for (final variant in ['base', 'cover', 'cover and outline']) {
      final beforeEdit = await store.execute(LoadBook(id));
      await store.execute(
        UpdateBook(
          id,
          BookProperties(
            title: beforeEdit.title,
            author: beforeEdit.author,
            series: beforeEdit.series,
            seriesOrder: beforeEdit.seriesOrder,
            cover: variant == 'base' ? null : cover,
            coverEdited: true,
          ),
        ),
      );
      await store.execute(
        UpdateBook(
          id,
          PublicationMetadata(
            outline: variant.endsWith('outline') ? outline : const [],
          ),
        ),
      );
      final samples = <int>[];
      for (var i = -5; i < runs; i++) {
        final position = ReadingPosition(
          progress: i.abs() / 100,
          anchor: {'page': 0},
        );
        final timer = Stopwatch()..start();
        await service.savePosition(id, position);
        if (i >= 0) samples.add(timer.elapsedMicroseconds);
      }
      samples.sort();
      results.add({
        'round': round,
        'variant': variant,
        'updates': runs,
        'medianMs': samples[runs ~/ 2] / 1000,
        'p95Ms': samples[(runs * .95).floor()] / 1000,
      });
    }
  }
  return results;
}
