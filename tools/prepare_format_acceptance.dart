import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:path/path.dart' as p;

// The shell probe supplies a newly owned, disposable profile. The second phase
// persists the *native engine's* captured range, clears caches and reopens it.
Future<void> main(List<String> args) async {
  if (args.length < 2 || !p.isAbsolute(args[0]) || !p.isAbsolute(args[1])) {
    throw ArgumentError('Supply absolute disposable profile and fixture paths');
  }
  final root = args[0];
  final preparation = Stopwatch()..start();
  var store = await ReadingDataStore.open(root);
  try {
    var workspace = await store.execute(OpenPath(args[1]));
    var book = workspace.books.single;
    if (args.length > 2) {
      final saved = jsonDecode(await File(args[2]).readAsString()) as Map;
      await store.execute(
        SaveReading.position(
          book.id,
          ReadingPosition(anchor: saved['anchor'], progress: 0),
        ),
      );
      await store.execute(
        UpdateBook(
          book.id,
          BookAppearance({'publisher': false, 'size': 28, 'margin': 40}),
        ),
      );
      await store.execute(
        UpdateBook(
          book.id,
          PublicationMetadata(
            outline: saved['outlineProof'] is List
                ? [
                    for (final (index, row)
                        in (saved['outlineProof'] as List).indexed)
                      {
                        ...row as Map,
                        'id': 'outline:$index',
                        'depth': index == 0 ? 0 : 1,
                      },
                  ]
                : null,
          ),
        ),
      );
      for (final annotation in saved['annotations'] as List) {
        await store.execute(
          InsertAnnotation(
            ReadingAnnotation({
              ...(annotation as Map).cast<String, dynamic>(),
              'bookId': book.id,
              'note': 'Private native proof note',
              'created': 1,
            }),
          ),
        );
      }
      // Release owned inspection staging before deleting caches, then actually
      // reopen SQLite and revalidate the original for the next renderer process.
      await store.close();
      final cache = Directory(p.join(root, 'cache'));
      if (await cache.exists()) await cache.delete(recursive: true);
      store = await ReadingDataStore.open(root);
      workspace = await store.execute(OpenPath(args[1]));
      book = workspace.books.single;
      final annotations = await store.execute(LoadAnnotations(book.id));
      saved['anchor'] = book.anchor;
      saved['annotations'] = [
        for (final annotation in annotations)
          {
            'id': annotation.id,
            'annotationKind': annotation.kind.name,
            'anchor': annotation.anchor,
            'text': annotation.text,
            'color': annotation.color.name,
            'reference': annotation.reference,
          },
      ];
      if (saved['outlineProof'] is List) {
        saved['outlineProof'] = [
          for (final row in book.details.outline!)
            {
              for (final key in ['label', 'href', 'anchor']) key: row[key],
            },
        ];
      }
      await File(args[2]).writeAsString(jsonEncode(saved));
    }
    final descriptor = await store.execute(
      PreparePublication(
        book.id,
        book.path,
        validationToken: book.source.validationToken,
      ),
    );
    stdout.writeln(
      jsonEncode({
        ...descriptor.toJson(),
        'id': book.id,
        'format': book.format,
        'preparationMs': preparation.elapsedMilliseconds,
      }),
    );
  } finally {
    await store.close();
  }
}
