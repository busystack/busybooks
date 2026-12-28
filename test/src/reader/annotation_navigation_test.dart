import 'dart:async';
import 'dart:io';

import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/annotations/presentation/annotation_popover.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/presentation/book_header.dart';
import 'package:busybooks/src/book_workspace/presentation/book_navigation.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/search/book_search_widgets.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

class CachedSearchSnapshot extends BookSearchController {
  CachedSearchSnapshot();
  // Model a cached/asynchronously delivered snapshot independently of its
  // record's lifetime. The presentation must still consult the data owners.
  void deliver(BookSearchState snapshot) => state = snapshot;
}

void main() {
  testWidgets(
    'annotation popover sends note text only to the native application editor',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.openSelectionNote();
        await f.reader.highlight(note: 'A private annotation');
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(annotationPopoverChannel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'show' ? true : null;
      });
      try {
        final bookId = f.state.bookId!,
            annotationId = f.reader.annotations.single.id;
        await mountHeaderApplication(tester, f, '/read/$bookId');
        await pumpUntilWorker(tester, () => f.reader.interactive);
        final session = f.reader.sessionId;
        Future<void> activate(int activation) => f.checkedEvent('annotation', {
          'id': annotationId,
          'activation': activation,
          'rect': {'x': 12, 'y': 16, 'width': 48, 'height': 20},
        });
        await runWorkerAction(tester, () => activate(8));
        await pumpUntilWorker(
          tester,
          () => calls.any((call) => call.method == 'show'),
        );
        final show = calls.singleWhere((call) => call.method == 'show');
        expect(show.arguments['note'], 'A private annotation');
        expect((show.arguments['anchor'] as List)[2], 48);
        expect(
          f.dispatches.any(
            (command) => '$command'.contains('A private annotation'),
          ),
          isFalse,
        );
        await runWorkerAction(tester, () => activate(7));
        expect(calls.where((call) => call.method == 'show'), hasLength(1));

        Future<void> editor(String action, [String? value]) async {
          final reply = Completer<void>();
          ServicesBinding.instance.channelBuffers.push(
            annotationPopoverChannel.name,
            annotationPopoverChannel.codec.encodeMethodCall(
              MethodCall('event', {
                'id': show.arguments['id'],
                'action': action,
                'value': value,
              }),
            ),
            (_) => reply.complete(),
          );
          await reply.future;
        }

        await runWorkerAction(tester, () async {
          await editor('edit');
          await editor('change', 'Revised private annotation');
          await editor('dismiss');
          await f.notes.flush();
        });
        expect(calls.where((call) => call.method == 'dismiss'), hasLength(1));
        expect(f.reader.sessionId, session);
        expect(f.reader.annotations.single.note, 'Revised private annotation');
        expect(
          f.dispatches.any(
            (command) => '$command'.contains('Revised private annotation'),
          ),
          isFalse,
        );
      } finally {
        await disposeHeaderApplication(tester, f);
        messenger.setMockMethodCallHandler(annotationPopoverChannel, null);
      }
    },
  );
  for (final outcome in ['unresolved', 'geometryUnavailable']) {
    testWidgets('explicit note action recovers $outcome at the sidebar row', (
      tester,
    ) async {
      late ReaderFixture f;
      late ReadingAnnotation annotation;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.openSelectionNote();
        await f.reader.highlight(note: 'Saved note for recovery');
        annotation = f.reader.annotations.single;
      });
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(annotationPopoverChannel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'show' ? true : null;
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${annotation.bookId}');
        await pumpUntilWorker(tester, () => f.reader.interactive);
        f.onDispatch = (command) async {
          if (command['action'] == 'activateAnnotation') {
            await f.checkedEvent('annotationResult', {
              'request': command['request'],
              'id': command['id'],
              'outcome': outcome,
            });
          }
        };
        final header = tester.element(find.byType(BookHeader));
        await runWorkerAction(
          tester,
          () => showAnnotations(
            header,
            header as WidgetRef,
            annotation.bookId,
            annotationId: annotation.id,
            editNote: true,
          ),
        );
        await pumpUntilWorker(
          tester,
          () => calls.any((call) => call.method == 'show'),
        );
        final popup =
            calls.singleWhere((call) => call.method == 'show').arguments as Map;
        expect(popup['unavailable'], true);
        expect(popup['editing'], true);
        expect(popup['note'], 'Saved note for recovery');
        final row = tester.getRect(
          find.byKey(ValueKey('annotation-row-${annotation.id}')),
        );
        final anchor = popup['anchor'] as List;
        expect(
          row.contains(Offset(anchor[0] as double, anchor[1] as double)),
          isTrue,
          reason: 'Native anchor $anchor must start in the laid-out row $row',
        );
        await runWorkerAction(tester, () async {
          await annotationHostEvent(
            popup['id'] as int,
            'change',
            text: 'Recovered edit',
            inputRevision: 1,
          );
          await f.notes.flush();
        });
        expect(f.reader.annotations.single.note, 'Recovered edit');
        expect(f.reader.annotations.single.anchor, annotation.anchor);
        expect(
          f.dispatches.any((command) => '$command'.contains('Recovered edit')),
          false,
        );
      } finally {
        await disposeHeaderApplication(tester, f);
        messenger.setMockMethodCallHandler(annotationPopoverChannel, null);
      }
    });
  }

  for (final (initial, operation) in [
    ('Original note', 'confirm'),
    ('', 'confirm'),
    ('Original note', 'cancel'),
    ('Original note', 'fail'),
    ('Original note', 'newer'),
  ]) {
    testWidgets(
      'failed native edit preserves the right buffer after $operation (${initial.isEmpty ? 'empty' : 'saved'} baseline)',
      (tester) async {
        late ReaderFixture f;
        late AnnotationStoreGate gate;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
            wrapStore: (store) => gate = AnnotationStoreGate(store),
          );
          await f.openSelectionNote();
          await f.reader.highlight(note: initial);
        });
        final calls = <MethodCall>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(annotationPopoverChannel, (
          call,
        ) async {
          calls.add(call);
          return ['show', 'restoreEditor'].contains(call.method) ? true : null;
        });
        try {
          final annotation = f.reader.annotations.single;
          await mountHeaderApplication(tester, f, '/read/${annotation.bookId}');
          await pumpUntilWorker(tester, () => f.reader.interactive);
          await runWorkerAction(
            tester,
            () => f.checkedEvent('annotation', {
              'id': annotation.id,
              'activation': 1,
              'rect': {'x': 12, 'y': 16, 'width': 48, 'height': 20},
            }),
          );
          final id =
              (calls.singleWhere((call) => call.method == 'show').arguments
                      as Map)['id']
                  as int;
          await runWorkerAction(tester, () async {
            await annotationHostEvent(id, 'edit');
            gate.fail = true;
            await annotationHostEvent(
              id,
              'change',
              text: 'Failed edit',
              inputRevision: 6,
            );
            await expectLater(
              f.notes.save(annotation.id),
              throwsA(isA<FileSystemException>()),
            );
          });
          expect(
            calls.where((call) => call.method == 'restoreEditor'),
            isEmpty,
          );
          expect(
            calls.where(
              (call) =>
                  call.method == 'status' &&
                  (call.arguments as Map).containsKey('note'),
            ),
            isEmpty,
          );
          gate.fail = operation == 'fail';
          final discard = annotationHostEvent(id, 'discard');
          await pumpUntilWorker(
            tester,
            () => find.byType(BusyBooksDialogShell).evaluate().isNotEmpty,
          );
          if (operation == 'newer') {
            await runWorkerAction(
              tester,
              () => annotationHostEvent(
                id,
                'change',
                text: 'Newer buffered input',
                inputRevision: 7,
              ),
            );
          }
          await tester.tap(
            find.widgetWithText(
              BusyBooksDialogButton,
              operation == 'cancel' ? 'Cancel' : 'Discard',
            ),
          );
          await runWorkerAction(tester, () => discard);
          expect(calls.where((call) => call.method == 'resume'), hasLength(1));
          final restores = calls.where(
            (call) => call.method == 'restoreEditor',
          );
          if (operation == 'confirm') {
            expect(restores.single.arguments, {
              'id': id,
              'inputRevision': 6,
              'note': initial,
              'hasNote': initial.isNotEmpty,
              'editing': false,
            });
            expect(f.drafts.drafts[annotation.id], isNull);
            expect(f.reader.annotations.single.note, initial);
          } else if (operation == 'newer') {
            expect(restores.single.arguments, {
              'id': id,
              'inputRevision': 7,
              'note': 'Newer buffered input',
              'hasNote': true,
              'editing': true,
            });
            await runWorkerAction(tester, f.notes.flush);
            expect(f.reader.annotations.single.note, 'Newer buffered input');
          } else {
            expect(restores, isEmpty);
            expect(f.drafts.drafts[annotation.id]!.text, 'Failed edit');
          }
          expect(
            f.dispatches.any((command) => '$command'.contains('Failed edit')),
            false,
          );
        } finally {
          gate.fail = false;
          await disposeHeaderApplication(tester, f);
          messenger.setMockMethodCallHandler(annotationPopoverChannel, null);
        }
      },
    );
  }
  test('a superseded annotation result cannot open another note', () async {
    final f = await ReaderFixture.create('text.pdf');
    final popovers = <Map<String, dynamic>>[];
    final listener = f.reader.events.stream
        .where((e) => e['type'] == 'annotationPopover')
        .listen(popovers.add);
    try {
      await f.openSelectionNote();
      await f.reader.highlight(note: 'First note');
      final first = f.reader.annotations.single;
      final second = ReadingAnnotation({
        ...first.toJson(),
        'id': 'annotation-second-open',
        'note': 'Second note',
      });
      await f.container
          .read(workspaceControllerProvider.notifier)
          .saveAnnotation(second);
      Future<void> navigate(AnnotationOpenRequest request) =>
          f.reader.navigateFromSidebar(
            request.annotation.anchor,
            bookId: request.annotation.bookId,
            annotation: request,
          );
      final old = f.reader.beginAnnotationOpen(
        first,
        editing: true,
        ownsRoute: () => true,
      );
      final oldDispatch = navigate(old);
      await waitForReader(
        () => f.dispatches.any(
          (d) => d['request'] == old.id && d['action'] == 'activateAnnotation',
        ),
      );
      final current = f.reader.beginAnnotationOpen(
        second,
        editing: false,
        ownsRoute: () => true,
      );
      final currentDispatch = navigate(current);
      await waitForReader(
        () => f.dispatches.any(
          (d) =>
              d['request'] == current.id && d['action'] == 'activateAnnotation',
        ),
      );
      await f.checkedEvent('annotationResult', {
        'request': old.id,
        'id': first.id,
        'outcome': 'unresolved',
      });
      await f.checkedEvent('annotationResult', {
        'request': current.id,
        'id': second.id,
        'outcome': 'activated',
        'activation': 1,
        'rect': {'x': 5, 'y': 5, 'width': 16, 'height': 16},
      });
      await Future.wait([oldDispatch, currentDispatch]);
      expect(await old.finished, AnnotationOpenOutcome.superseded);
      expect(await current.finished, AnnotationOpenOutcome.activated);
      expect(
        (popovers.single['annotation'] as ReadingAnnotation).id,
        second.id,
      );
      expect(f.reader.ownsAnnotationRecovery(old), false);
    } finally {
      await listener.cancel();
      await f.dispose();
    }
  });

  test('English and German annotation help use Note terminology', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final de = lookupAppLocalizations(const Locale('de'));
    expect(en.addNote, 'Add Note');
    expect(en.editNote, 'Edit Note');
    expect(en.backupHelp, contains('annotations, notes and preferences'));
    expect(en.removeAnnotationHelp, 'Delete this annotation and its note?');
    expect(
      en.regionPreviewUnavailable,
      'Region preview unavailable. The note is still accessible.',
    );
    expect(en.annotationLocationUnavailable, isNotEmpty);
    expect(de.addNote, contains('Notiz'));
    expect(de.editNote, contains('Notiz'));
    expect(de.backupHelp, contains('Anmerkungen, Notizen und Einstellungen'));
    expect(de.removeAnnotationHelp, 'Diese Anmerkung und ihre Notiz löschen?');
    expect(
      de.regionPreviewUnavailable,
      'Bereichsvorschau nicht verfügbar. Die Notiz bleibt zugänglich.',
    );
    expect(de.annotationLocationUnavailable, isNotEmpty);
  });

  testWidgets(
    'cached annotation search membership cannot revive a deleted record',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          searchController: CachedSearchSnapshot.new,
        );
        await f.openSelectionNote();
        await f.reader.highlight(note: 'Deleted search needle');
      });
      try {
        final id = f.state.bookId!;
        await mountHeaderApplication(tester, f, '/read/$id');
        await runWorkerAction(
          tester,
          () => f.searchController.open(
            category: BookSearchCategory.annotations,
            query: 'needle',
          ),
        );
        final snapshot = f.search;
        final annotation =
            (snapshot.results.single as AnnotationSearchResult).annotation;
        await runWorkerAction(
          tester,
          () => f.notes.deleteAnnotation(
            annotation.id,
            confirm: () async => true,
          ),
          settle: false,
        );
        (f.searchController as CachedSearchSnapshot).deliver(snapshot);
        expect(f.search.results, contains(snapshot.results.single));
        final header = tester.element(find.byType(BookHeader));
        await runWorkerAction(
          tester,
          () => activateBookSearchResult(
            header,
            header as WidgetRef,
            snapshot.results.single,
            snapshot.generation,
          ),
          settle: false,
        );
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          '/read/$id',
        );
        expect(f.sidebar.selectedAnnotation, isNot(annotation.id));
        expect(f.search.generation, greaterThan(snapshot.generation));
        await pumpUntilWorker(tester, () => !f.search.loading);
        expect(f.search.results, isEmpty);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  for (final category in [
    BookSearchCategory.annotations,
    BookSearchCategory.bookmarks,
  ]) {
    for (final change in ['deleted', 'query', 'category', 'book']) {
      testWidgets(
        'annotation search ${category.name} activation rejects a queued $change change',
        (tester) async {
          late ReaderFixture f;
          final entered = Completer<void>(), proceed = Completer<void>();
          await runWorkerAction(tester, () async {
            f = await ReaderFixture.create(
              'text.pdf',
              windowControls: WindowControlService(
                nativeWindow: HeaderWindow(),
              ),
            );
            await f.openSelectionNote();
            await f.event('location', {
              'anchor': {'page': 0},
            });
            const note = 'Search target needle';
            if (category == BookSearchCategory.bookmarks) {
              await f.reader.toggleBookmark(note: note);
            } else {
              await f.reader.highlight(note: note);
            }
          });
          try {
            final id = f.state.bookId!,
                annotation = f.reader.annotations.single;
            await mountHeaderApplication(tester, f, '/read/$id');
            await runWorkerAction(
              tester,
              () =>
                  f.searchController.open(category: category, query: 'needle'),
            );
            final snapshot = f.search;
            final header = tester.element(find.byType(BookHeader));
            final workspace = f.container.read(
              workspaceControllerProvider.notifier,
            );
            var destination = '/read/$id';
            await runWorkerAction(tester, () async {
              final holding = workspace.navigate(() async {
                entered.complete();
                await proceed.future;
              });
              await entered.future;
              final activation = activateBookSearchResult(
                header,
                header as WidgetRef,
                snapshot.results.single,
                snapshot.generation,
              );
              switch (change) {
                case 'deleted':
                  await f.notes.deleteAnnotation(
                    annotation.id,
                    confirm: () async => true,
                  );
                case 'query':
                  f.searchController.query('different query');
                case 'category':
                  await f.searchController.open(
                    category: category == BookSearchCategory.bookmarks
                        ? BookSearchCategory.annotations
                        : BookSearchCategory.bookmarks,
                  );
                case 'book':
                  final other = await workspace.openPath(
                    p.absolute('test/fixtures/reflowable.epub'),
                  );
                  destination = '/read/${other.books.single.id}';
                  f.container.read(appRouterProvider).go(destination);
              }
              proceed.complete();
              await Future.wait([holding, activation]);
            }, settle: false);
            expect(
              f.container
                  .read(appRouterProvider)
                  .routeInformationProvider
                  .value
                  .uri
                  .path,
              destination,
            );
            expect(f.sidebar.selectedAnnotation, isNot(annotation.id));
            expect(tester.takeException(), isNull);
          } finally {
            if (!proceed.isCompleted) proceed.complete();
            await disposeHeaderApplication(tester, f);
          }
        },
      );
    }
  }
}
