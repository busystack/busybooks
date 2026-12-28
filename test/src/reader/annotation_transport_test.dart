import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/annotation_limits.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

String transportNote(String encoding) => switch (encoding) {
  'ASCII' => 'A' * 70000,
  'multibyte' => '漢📘' * 30000,
  _ => '\u0001' * 180000,
};

void expectRendererCopy(Map message, List<ReadingAnnotation> sources) {
  final value =
      message[message['action'] == 'open' ? 'annotations' : 'value'] as List;
  expectSync(value.length, sources.length);
  final byId = {for (final a in sources) a.id: a};
  for (final entry in value) {
    final a = byId[entry['id']]!;
    expectSync((entry as Map).containsKey('note'), isFalse);
    expectSync(entry, _rendererFields(a));
  }
}

Map<String, dynamic> _rendererFields(ReadingAnnotation annotation) => {
  'id': annotation.id,
  'annotationKind': annotation.kind.name,
  'anchor': annotation.anchor,
  'color': annotation.color.name,
  'hasNote': annotation.note.trim().isNotEmpty,
};

Future<void> verifyColdNotes(
  ReaderFixture f,
  List<ReadingAnnotation> expected,
) async {
  final id = f.state.bookId!;
  Map<String, Map<String, dynamic>> byId(Iterable<ReadingAnnotation> values) =>
      {for (final a in values) a.id: a.toJson()};
  final records = await f.store.execute(LoadAnnotations(id));
  final stored = byId(records);
  expectSync(stored, byId(expected));
  expectSync(byId(f.reader.annotations), stored);
  for (final a in f.reader.annotations) {
    expectSync(f.drafts.effectiveNote(a), stored[a.id]!['note']);
  }
  final markdown = p.join(f.directory.path, 'cold-open.md');
  await f.store.execute(ExportMarkdown(id, markdown));
  final text = await File(markdown).readAsString();
  final sections = text.split('\n## ').skip(1).toList();
  expectSync(sections.length, expected.length);
  for (final a in expected) {
    final anchor = '<!-- BusyBooks anchor: ${jsonEncode(a.anchor)} -->';
    final section = sections.singleWhere((s) => s.contains(anchor));
    // Match within its own anchored section. Searching a megabyte of repeated
    // prefixes for every long note would exercise substring complexity rather
    // than the export contract, and would not establish the right association.
    expectSync(section, contains(a.note));
    if (a.text.isNotEmpty) expectSync(section, contains(a.text));
    expectSync(section, contains(a.reference));
  }
  final archive = p.join(f.directory.path, 'cold-open.busybooks');
  await f.reader.flush();
  await f.notes.flush();
  await f.store.execute(CreateBackup(archive, preferences: {}));
  final restored = await ReadingDataStore.open(
    p.join(f.directory.path, 'cold-restored'),
  );
  try {
    await restored.execute(RestoreBackup(archive));
    expectSync(byId(await restored.execute(LoadAnnotations(id))), stored);
  } finally {
    await restored.close();
  }
}

void main() {
  test('hundreds of annotations reopen through bounded commands after store restart', () async {
    var f = await ReaderFixture.create('text.pdf', initialize: false);
    var disposed = false;
    final directory = f.directory;
    try {
      final workspace = f.container.read(workspaceControllerProvider.notifier);
      for (var i = 0; i < 400; i++) {
        await workspace.saveAnnotation(
          ReadingAnnotation({
            'id': 'annotation-batch-$i',
            'kind': 'annotation',
            'bookId': f.state.bookId!,
            'annotationKind': 'highlight',
            'anchor': {
              'page': 0,
              'segments': [
                {
                  'page': 0,
                  'start': i,
                  'text': 'passage $i',
                  'boxes': [
                    for (var line = 0; line < 180; line++)
                      [10.0, 20.0 + line, 30.0, 21.0 + line],
                  ],
                },
              ],
            },
            'text': 'Saved quotation $i ${'漢' * 1200}',
            'reference': 'Page 1',
            'note': 'Private $i',
            'color': 'yellow',
            'created': i,
          }),
        );
      }
      final expected = [
        for (final a in f.reader.annotations) _rendererFields(a),
      ];
      expect(utf8.encode(jsonEncode(expected)).length, greaterThan(1048576));
      await f.dispose(deleteDirectory: false);
      disposed = true;
      f = await ReaderFixture.create(
        'text.pdf',
        profileDirectory: directory,
        initialize: false,
      );
      disposed = false;
      await f.finishColdOpen();
      final messages = f.acceptedDispatches
          .where(
            (m) => m['action'] == 'annotations' && m['session'] == f.session,
          )
          .toList();
      expect(messages.length, greaterThan(1));
      expect(messages.last['complete'], isTrue);
      expect(
        jsonDecode(messages.map((m) => m['chunk'] as String).join()),
        expected,
      );
      expect(
        f.acceptedDispatches
            .lastWhere((m) => m['action'] == 'open')
            .containsKey('annotations'),
        isFalse,
      );
      expect(f.dispatchFailures, 0);
      expect(f.reader.annotations.length, 400);
      expect(
        (await f.store.execute(LoadAnnotations(f.state.bookId!))).length,
        400,
      );
      await f.reader.syncAnnotations();
      expect(f.dispatchFailures, 0);
    } finally {
      if (!disposed) {
        await f.dispose();
      } else if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });
  for (final format in ['epub', 'pdf']) {
    final fixture = format == 'pdf' ? 'text.pdf' : 'reflowable.epub';
    for (final restart in ['reader close', 'fresh controllers and store']) {
      for (final content in ['escaped', 'combined ASCII', 'multibyte']) {
        testWidgets(
          'cold open $format after $restart retains $content private notes',
          (tester) async {
            tester.view.physicalSize = const Size(1100, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            late ReaderFixture f;
            await runWorkerAction(tester, () async {
              f = await ReaderFixture.create(fixture);
              final workspace = f.container.read(
                workspaceControllerProvider.notifier,
              );
              for (var i = 0; i < (content == 'combined ASCII' ? 18 : 1); i++) {
                final note = switch (content) {
                  'combined ASCII' => '${'A' * 60000} private $i',
                  'multibyte' => transportNote('multibyte') * 6,
                  _ => transportNote('escaped'),
                };
                expectSync(validAnnotationText(note), isTrue);
                await workspace.saveAnnotation(
                  ReadingAnnotation({
                    'id': 'annotation-cold-$i',
                    'kind': 'annotation',
                    'bookId': f.state.bookId!,
                    'annotationKind': i.isOdd ? 'bookmark' : 'highlight',
                    'anchor': format == 'epub'
                        ? {'cfi': 'epubcfi(/6/2!/4/2/1:${i + 1})', 'index': 0}
                        : {
                            'page': 0,
                            'textOffset': i,
                            'textLength': 3,
                            'segments': [
                              {
                                'page': 0,
                                'start': i,
                                'text': 'ABC',
                                'boxes': [
                                  [10.0, 10.0, 30.0, 20.0],
                                ],
                              },
                            ],
                          },
                    'text': i.isOdd ? '' : 'Saved passage $i',
                    'reference': format == 'epub' ? 'Chapter 1' : 'Page 1',
                    'note': note,
                    'color': i.isOdd ? 'blue' : 'yellow',
                    'created': i,
                  }),
                );
              }
            });
            final expected = f.reader.annotations.toList();
            final retained = [for (final a in expected) jsonEncode(a.toJson())];
            // The notes alone exceed the complete ordinary dispatch budget.
            // The real native-contract mock below must accept the projected open.
            expect(
              utf8
                  .encode(
                    jsonEncode({
                      'annotations': expected.map((a) => a.toJson()).toList(),
                    }),
                  )
                  .length,
              greaterThan(1048576),
            );
            final directory = f.directory;
            var disposed = false;
            try {
              await runWorkerAction(tester, () async {
                final id = f.state.bookId!;
                final oldSession = f.session;
                if (restart == 'reader close') {
                  await f.reader.close();
                  expectSync(f.state.bookId, isNull);
                  expectSync(f.calls.last.method, 'close');
                  await f.reader.open(id);
                } else {
                  await f.dispose(deleteDirectory: false);
                  disposed = true;
                  f = await ReaderFixture.create(
                    fixture,
                    profileDirectory: directory,
                    initialize: false,
                  );
                  disposed = false;
                }
                expectSync(f.session, isNot(oldSession));
                await f.finishColdOpen();
                expectRendererCopy(
                  f.acceptedDispatches.lastWhere((m) => m['action'] == 'open'),
                  expected,
                );
                expectSync([
                  for (final a in expected) jsonEncode(a.toJson()),
                ], retained);
                // Exercise the renderer's actual highlight interaction route:
                // EPUB resolves its CFI, PDF sends the drawn mark's stable ID.
                final request = f.reader.events.stream.firstWhere(
                  (e) => e['type'] == 'selectionMenu',
                );
                await f.checkedEvent(
                  'annotation',
                  format == 'epub'
                      ? {'cfi': expected.first.anchor['cfi']}
                      : {'id': expected.first.id},
                );
                final target =
                    (await request)['target'] as ReaderSelectionTarget;
                expectSync(target.annotationId, expected.first.id);
                expectSync(
                  f.reader.controls.selectionAnnotation(target)!.note,
                  expected.first.note,
                );
                expectSync(target.passage!.containsKey('note'), false);
              });
              final edited = '${expected.first.note}\nEdited after cold open';
              await runWorkerAction(tester, () async {
                f.notes.edit(expected.first, edited);
                await f.notes.flush();
                expectSync(f.reader.annotations.first.note, edited);
              });
              expect(expected.first.note, isNot(edited));
              expect([
                for (final a in expected) jsonEncode(a.toJson()),
              ], retained);
              final current = [
                ReadingAnnotation.withNote(expected.first, edited),
                ...expected.skip(1),
              ];
              await tester.pumpWidget(const SizedBox.shrink());
              f.onNativeCall = null;
              await runWorkerAction(tester, () async {
                await f.reader.syncAnnotations();
                final updates = f.acceptedDispatches.where(
                  (m) => m['action'] == 'annotations',
                );
                expectSync(updates, isNotEmpty);
                expectRendererCopy(updates.last, current);
                expectSync(f.rejectedDispatches, isEmpty);
              });
              await runWorkerAction(tester, () => verifyColdNotes(f, current));
              expect(tester.takeException(), isNull);
            } finally {
              await tester.pumpWidget(const SizedBox.shrink());
              f.onNativeCall = null;
              if (!disposed) {
                await runWorkerAction(tester, f.dispose);
              } else {
                await tester.runAsync(() => directory.delete(recursive: true));
              }
            }
          },
        );
      }
    }
    test(
      'cold open $format keeps empty and short-note annotation behavior',
      () async {
        final f = await ReaderFixture.create(fixture);
        try {
          final id = f.state.bookId!;
          await f.reader.close();
          await f.reader.open(id);
          await f.finishColdOpen();
          expectRendererCopy(
            f.acceptedDispatches.lastWhere((m) => m['action'] == 'open'),
            [],
          );
          await f.checkedEvent('selection', {
            'anchor': format == 'pdf'
                ? {'page': 0}
                : {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
            'text': 'Saved short passage',
            'reference': format == 'pdf' ? 'Page 1' : 'Chapter 1',
          });
          await f.reader.highlight(note: 'Ordinary short private note');
          final saved = f.reader.annotations.single;
          await f.reader.close();
          await f.reader.open(id);
          await f.finishColdOpen();
          expectRendererCopy(
            f.acceptedDispatches.lastWhere((m) => m['action'] == 'open'),
            [saved],
          );
          await f.reader.syncAnnotations();
          expectRendererCopy(
            f.acceptedDispatches.lastWhere((m) => m['action'] == 'annotations'),
            [saved],
          );
          expect(saved.note, 'Ordinary short private note');
        } finally {
          await f.dispose();
        }
      },
    );
  }

  test(
    'maximum supported note persists and restores without a native surface',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.openSelectionNote();
        await f.reader.highlight(note: 'Baseline');
        final a = f.reader.annotations.single;
        final note = '\u0001' * maxAnnotationTextLength;
        f.notes.edit(a, note);
        await f.notes.save(a.id);
        await f.verifyNote(a.id, note);
      } finally {
        await f.dispose();
      }
    },
  );
}
