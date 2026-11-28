import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/annotations/application/annotation_drafts.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Settings implements LocalSettingsStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, dynamic> value) async {}
}

void main() {
  testWidgets(
    'cancelling Discard retains the draft and resumes autosave',
    (tester) => _discardRegression(tester, mode: 'cancel'),
  );
  testWidgets(
    'Annotation deletion remains deleted through export, backup and reopen',
    (tester) => _discardRegression(tester, mode: 'delete'),
  );

  testWidgets(
    'confirmed Discard outlives autosave and restores the saved note in UI, export, backup and reopen',
    _discardRegression,
  );

  testWidgets(
    'A missing original retains editable annotation data without a native reader',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late Directory owned;
      late ReadingDataStore store;
      late ProviderContainer container;
      late String id;
      await tester.runAsync(() async {
        owned = await Directory.systemTemp.createTemp('busybooks-notebook-ui-');
        final file = await File('test/fixtures/text.pdf')
            .copy(p.join(owned.path, 'original.pdf'));
        store = await ReadingDataStore.open(p.join(owned.path, 'profile'));
        container = ProviderContainer(
          overrides: [
            readingDataStoreProvider.overrideWithValue(store),
            startupAppSettingsProvider.overrideWithValue(
              StartupAppSettings(AppSettings(), _Settings()),
            ),
          ],
        );
        final workspace = container.read(workspaceControllerProvider.notifier);
        id = (await workspace.openPath(file.path)).books.single.id;
        await workspace.saveAnnotation(
          ReadingAnnotation({
            'id': 'annotation-ui-highlight',
            'bookId': id,
            'annotationKind': 'highlight',
            'anchor': {'page': 0},
            'text': 'Saved quotation',
            'note': 'Initial private note',
            'reference': 'Page 1',
            'color': 'yellow',
            'created': 1,
          }),
        );
        await workspace.saveAnnotation(
          ReadingAnnotation({
            'id': 'annotation-ui-bookmark',
            'bookId': id,
            'annotationKind': 'bookmark',
            'anchor': {'page': 1},
            'text': '',
            'note': 'Bookmark detail',
            'reference': 'Page 2',
            'color': 'blue',
            'created': 2,
          }),
        );
        await file.delete();
        await workspace.loadBook(id, activate: true);
      });
      var nativeOpens = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(readerChannel, (call) async {
        if (call.method == 'open') nativeOpens++;
        return null;
      });
      try {
        container.read(appRouterProvider).go('/read/$id');
        final notes = container.read(annotationDraftsProvider.notifier);
        final workspace = container.read(workspaceControllerProvider);
        final item = workspace.annotations.firstWhere(
          (a) => a.id == 'annotation-ui-highlight',
        );
        await tester.runAsync(() async {
          notes.edit(item, 'Recovered note while unavailable');
          await notes.flush();
        });
        expect(
          container
              .read(workspaceControllerProvider)
              .annotations
              .firstWhere((a) => a.id == item.id)
              .note,
          'Recovered note while unavailable',
        );
        expect(nativeOpens, 0);
      } finally {
        messenger.setMockMethodCallHandler(readerChannel, null);
        container.dispose();
        await tester.runAsync(() async {
          await store.close();
          await owned.delete(recursive: true);
        });
      }
    },
  );
}

Future<void> _discardRegression(
  WidgetTester tester, {
  String mode = 'discard',
}) async {
  final expected = mode == 'delete'
      ? null
      : mode == 'cancel'
      ? 'Discarded edit'
      : 'Saved baseline';
  final expectedNotes = expected == null ? <String>[] : [expected];
  tester.view.physicalSize = const Size(1100, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  late Directory owned;
  late ReadingDataStore store;
  late ProviderContainer container;
  late String id;
  await tester.runAsync(() async {
    owned = await Directory.systemTemp.createTemp('busybooks-discard-ui-');
    store = await ReadingDataStore.open(p.join(owned.path, 'profile'));
    container = ProviderContainer(
      overrides: [
        readingDataStoreProvider.overrideWithValue(store),
        startupAppSettingsProvider.overrideWithValue(
          StartupAppSettings(AppSettings(), _Settings()),
        ),
      ],
    );
    final workspace = container.read(workspaceControllerProvider.notifier);
    id = (await workspace.openPath(p.absolute('test/fixtures/text.pdf')))
        .books
        .single
        .id;
    await workspace.saveAnnotation(
      ReadingAnnotation({
        'id': 'annotation-ui-discard',
        'bookId': id,
        'annotationKind': 'bookmark',
        'anchor': {'page': 0},
        'text': '',
        'note': 'Saved baseline',
        'reference': 'Page 1',
        'color': 'yellow',
        'created': 1,
      }),
    );
  });
  try {
    await tester.runAsync(() async {
      final workspace = container.read(workspaceControllerProvider.notifier);
      final controller = container.read(annotationDraftsProvider.notifier);
      final current = container
          .read(workspaceControllerProvider)
          .annotations
          .single;
      controller.edit(current, 'Discarded edit');
      final confirmation = Completer<bool>();
      final pending = mode == 'delete'
          ? workspace.deleteAnnotation(
              current.id,
              confirm: () => confirmation.future,
            )
          : controller.discard(current.id, confirm: () => confirmation.future);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      confirmation.complete(mode != 'cancel');
      await pending;
      await controller.flush();
    });
    await tester.runAsync(() async {
      expect(
        (await store.call('annotations', id) as List)
            .map((r) => r['note'])
            .toList(),
        expectedNotes,
      );
      final output = p.join(owned.path, 'notes.md');
      await store.call('exportMarkdown', {'id': id, 'path': output});
      final markdown = await File(output).readAsString();
      if (expected != null) expect(markdown, contains(expected));
      if (mode != 'cancel') expect(markdown, isNot(contains('Discarded edit')));
      if (mode == 'delete') expect(markdown, isNot(contains('Saved baseline')));
      final backup = p.join(owned.path, 'data.busybooks');
      await store.call('backup', {
        'path': backup,
        'preferences': <String, dynamic>{},
      });
      final manifest = jsonDecode(
        utf8.decode(
          ZipDecoder()
              .decodeBytes(await File(backup).readAsBytes())
              .files
              .single
              .content,
        ),
      ) as Map;
      expect(
        (manifest['records'] as List)
            .where((r) => r['kind'] == 'annotation')
            .map((r) => r['note'])
            .toList(),
        expectedNotes,
      );
    });
    await tester.pumpWidget(const SizedBox.shrink());
  } finally {
    container.dispose();
    await tester.runAsync(() async {
      await store.close();
      final reopened = await ReadingDataStore.open(
        p.join(owned.path, 'profile'),
      );
      try {
        expect(
          (await reopened.call('annotations', id) as List)
              .map((r) => r['note'])
              .toList(),
          expectedNotes,
        );
      } finally {
        await reopened.close();
        await owned.delete(recursive: true);
      }
    });
  }
}
