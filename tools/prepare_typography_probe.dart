import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/core/reading_preferences.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';

Future<void> main(List<String> args) async {
  final root = Directory(args.first).absolute.path;
  final store = await ReadingDataStore.open('$root/reading-profile');
  try {
    final workspace = await store.execute(
      OpenPath(
        args.length > 1 ? File(args[1]).absolute.path : '$root/typography.epub',
      ),
    );
    final book = workspace.books.single;
    if (args.contains('--saved-typography')) {
      await store.execute(
        UpdateBook(
          book.id,
          BookAppearance({
            ...defaultReadingAppearance,
            'font': {'family': 'Noto Serif'},
            'publisher': false,
          }),
        ),
      );
      final saved = await store.execute(LoadBook(book.id));
      await File('$root/committed-appearance.json')
          .writeAsString(jsonEncode(saved.appearance));
    }
    final descriptor = await store.execute(
      PreparePublication(
        book.id,
        book.path,
        validationToken: book.source.validationToken,
      ),
    );
    stdout.writeln(jsonEncode(descriptor));
  } finally {
    await store.close();
  }
}
