import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

const collectionMembers = 12;
const collectionChapters = 512;

/// Distinct publication identities, reused on subsequent visits to the same index.
Future<File> sessionPdf(Directory directory, List<int> bytes, int index) async {
  final file = File(p.join(directory.path, 'book-$index.pdf'));
  if (!await file.exists()) {
    await file.writeAsBytes([...bytes, ...utf8.encode('\n% book $index\n')]);
  }
  return file;
}

/// Keep the regression test and the profile-mode memory probe on the same workload.
Future<List<Book>> prepareSessionCollection(
  ProviderContainer container,
  Directory directory,
  List<int> bytes,
) async {
  final workspace = container.read(workspaceControllerProvider.notifier);
  await workspace.createCollection('Memory probe');
  await workspace.addBooks([
    for (var i = 0; i < collectionMembers; i++)
      (await sessionPdf(directory, bytes, i)).path,
  ]);
  final members = container.read(workspaceControllerProvider).books;
  if (members.length != collectionMembers) {
    throw StateError('Incomplete collection');
  }
  final metadata = PublicationMetadata(
    labels: List.generate(collectionChapters, (i) => 'Page $i'),
    outline: [
      for (var i = 0; i < collectionChapters; i++)
        {
          'id': 'outline:$i',
          'label': 'Chapter $i',
          'depth': 0,
          'href': '0',
          'anchor': {'page': 0},
        },
    ],
  );
  for (final member in members) {
    await workspace.service.updateBook(member.id, metadata);
  }
  await workspace.refreshWorkspace();
  return members;
}
