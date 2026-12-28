import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:path/path.dart' as p;

// Opens original fixtures and retains only a disposable resource-cache profile.
Future<void> main(List<String> arguments) async {
  if (arguments.length != 1 || !p.isAbsolute(arguments.single)) {
    throw ArgumentError('Supply an absolute, empty disposable profile path');
  }
  final root = Directory(arguments.single);
  if (await root.exists() && !await root.list().isEmpty) {
    throw ArgumentError('The probe profile must be empty');
  }
  final store = await ReadingDataStore.open(root.path);
  try {
    final descriptors = <Map<String, dynamic>>[];
    for (final name in [
      'reflowable.epub',
      'fixed-layout.epub',
      'text.pdf',
      'image-only.pdf',
      'formats/epub2.epub',
      'formats/epub2-dtbook.epub',
      'formats/representative.kepub.epub',
      'formats/fiction-utf8.fb2',
      'formats/fiction-utf16.fb2',
      'formats/fiction-cp1251.fb2',
      'formats/fiction.fb2.zip',
      'formats/fiction.fbz',
      'formats/comic-deflated.cbz',
      'formats/comic-stored.cbz',
      for (final generation in [4, 5])
        for (final profile in ['stored', 'compressed', 'solid'])
          'formats/comic-rar$generation-$profile.cbr',
    ]) {
      final workspace = await store.execute(
        OpenPath(p.absolute('test', 'fixtures', name)),
      );
      final book = workspace.books.single;
      final descriptor = await store.execute(
        PreparePublication(
          book.id,
          book.path,
          validationToken: book.source.validationToken,
        ),
      );
      descriptors.add({...descriptor.toJson(), 'format': book.format});
    }
    stdout.writeln(jsonEncode(descriptors));
  } finally {
    await store.close();
  }
}
