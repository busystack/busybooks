import 'dart:io';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_presentation.dart';
import 'package:busybooks/src/book_workspace/presentation/book_header.dart';
import 'package:busybooks/src/core/typography.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/search/book_search_widgets.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  testWidgets(
    'annotation search reveals a protected failed creation in Annotations',
    (tester) async {
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      late ReadingAnnotation pending;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          wrapStore: (store) => gate = AnnotationStoreGate(store),
        );
        await waitForReader(() => f.reader.interactive);
        await f.openSelectionNote();
        expect(f.state.selection?['text'], 'ABC');
        await f.reader.highlight(note: 'Saved note');
        pending = ReadingAnnotation({
          ...f.reader.annotations.single.toJson(),
          'id': 'annotation-unsaved-search',
        });
        f.notes.create(pending, 'Protected unsaved needle\nSecond line');
        gate.failPut = true;
        await expectLater(
          f.notes.save(pending.id),
          throwsA(isA<FileSystemException>()),
        );
      });
      try {
        final id = pending.bookId;
        await mountHeaderApplication(tester, f, '/read/$id');
        await runWorkerAction(
          tester,
          () => f.searchController.open(
            category: BookSearchCategory.annotations,
            query: 'unsaved needle',
          ),
        );
        final snapshot = f.search;
        expect(
          (snapshot.results.single as AnnotationSearchResult).annotation.id,
          pending.id,
        );
        expect(
          f.container
              .read(workspaceControllerProvider)
              .annotations
              .any((a) => a.id == pending.id),
          false,
        );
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
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(ValueKey('annotation-row-${pending.id}'))
              .evaluate()
              .isNotEmpty,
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
        expect(f.sidebar.selectedAnnotation, pending.id);
        expect(
          f.drafts.drafts[pending.id]!.text,
          'Protected unsaved needle\nSecond line',
        );
        expect(
          find.byKey(ValueKey('annotation-row-${pending.id}')),
          findsOneWidget,
        );
      } finally {
        gate.failPut = false;
        try {
          await runWorkerAction(tester, f.notes.flush, settle: false);
        } finally {
          await disposeHeaderApplication(tester, f);
        }
      }
    },
  );

  for (final legacyOrigin in ['notebook', 'split']) {
    for (final narrow in [false, true]) {
      testWidgets(
        'repository note activation reveals exact missing-book annotation and retains scope (origin: $legacyOrigin, narrow: $narrow)',
        (tester) async {
          late ReaderFixture f;
          late String owner, collectionId, originId;
          await runWorkerAction(tester, () async {
            f = await ReaderFixture.create(
              'text.pdf',
              windowControls: WindowControlService(
                nativeWindow: HeaderWindow(),
              ),
            );
            originId = f.state.bookId!;
            final source = File(
              p.join(f.directory.path, 'Other publication.pdf'),
            );
            await source.writeAsBytes([
              ...await File('test/fixtures/text.pdf').readAsBytes(),
              ...'\n% different saved publication\n'.codeUnits,
            ]);
            await f.container
                .read(appSettingsControllerProvider.notifier)
                .update({'grid': false});
            final workspace = f.container.read(
              workspaceControllerProvider.notifier,
            );
            final original = f.reader.book!;
            await workspace.createCollection('Origin collection');
            collectionId = f.container
                .read(workspaceControllerProvider)
                .workspace!
                .id;
            await workspace.addBooks([original.path, source.path]);
            owner = f.container
                .read(workspaceControllerProvider)
                .books
                .firstWhere((b) => b.id != originId)
                .id;
            await f.store.execute(
              InsertAnnotation(
                ReadingAnnotation({
                  'id': 'annotation-cross-book-note',
                  'bookId': owner,
                  'annotationKind': 'highlight',
                  'text': 'Cross-book quotation',
                  'note': 'Exact missing-original needle',
                  'reference': 'Page 1',
                  'anchor': {'page': 0},
                  'color': 'yellow',
                  'created': 1,
                }),
              ),
            );
            await source.delete();
            await workspace.loadBook(originId, activate: true);
          });
          try {
            await mountHeaderApplication(tester, f, '/$legacyOrigin/$originId');
            tester.view.physicalSize = Size(narrow ? 540 : 1200, 850);
            await tester.pumpAndSettle();
            final scope = BookSearchScope(
              BookSearchScopeKind.currentCollection,
              id: collectionId,
              name: 'Origin collection',
            );
            await runWorkerAction(
              tester,
              () => f.searchController.open(
                category: BookSearchCategory.annotations,
                query: 'needle',
                scope: scope,
              ),
            );
            expect(f.search.results, hasLength(1));
            final row = find.byKey(
              ValueKey('$owner:annotation-cross-book-note'),
            );
            await tester.tap(row);
            await pumpUntilWorker(
              tester,
              () =>
                  f.container
                          .read(appRouterProvider)
                          .routeInformationProvider
                          .value
                          .uri
                          .path ==
                      readingRoute(owner) &&
                  f.state.bookId == owner &&
                  f.state.error != null,
              settle: false,
            );
            await runWorkerAction(
              tester,
              () => Future<void>.delayed(const Duration(milliseconds: 500)),
              settle: false,
            );
            final ui = f.container.read(bookSidebarProvider(owner));
            final data = f.container.read(workspaceControllerProvider);
            expect(
              find.byKey(
                const ValueKey('annotation-row-annotation-cross-book-note'),
              ),
              findsOneWidget,
              reason:
                  'panel=${ui.panel}, open=${ui.open}, selected=${ui.selectedAnnotation}, '
                  'records=${data.annotations.map((a) => a.id).toList()}, '
                  'search=${f.search.active}, path=${f.container.read(appRouterProvider).routeInformationProvider.value.uri}, '
                  'error=${f.state.error}',
            );
            expect(f.search.scope, scope);
            expect(f.search.query, 'needle');
            expect(f.search.active, false);
            expect(f.search.results, isEmpty);
            expect(
              f.container.read(workspaceControllerProvider).workspace!.id,
              collectionId,
            );
            expect(tester.takeException(), isNull);
          } finally {
            await disposeHeaderApplication(tester, f);
          }
        },
      );
    }
  }
  testWidgets(
    'narrow Books activation dismisses search and ordinary sidebar before reader handoff',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        final book = f.reader.book!;
        await mountHeaderApplication(tester, f, '/');
        tester.view.physicalSize = const Size(540, 850);
        await tester.pumpAndSettle();
        await runWorkerAction(
          tester,
          () => f.searchController.open(
            category: BookSearchCategory.books,
            query: book.title,
          ),
        );
        expect(f.search.results, hasLength(1));
        final opens = f.calls.where((c) => c.method == 'open').length;
        await tester.tap(find.byKey(ValueKey(book.id)));
        await pumpUntilWorker(
          tester,
          () => f.calls.where((c) => c.method == 'open').length > opens,
          settle: false,
        );
        await runWorkerAction(tester, () async {
          await f.event('ready');
          await f.event('opened', {
            'typography': TypographyCapabilities.none.toJson(),
          });
        });
        await pumpUntilWorker(
          tester,
          () =>
              f.container
                      .read(appRouterProvider)
                      .routeInformationProvider
                      .value
                      .uri
                      .path ==
                  '/read/${book.id}' &&
              f.state.surfaceVisible &&
              f.state.ready,
        );
        expect(f.search.active, false);
        expect(f.search.results, isEmpty);
        expect(f.container.read(bookSidebarProvider(book.id)).open, false);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
  for (final legacyOrigin in ['notebook', 'split']) {
    for (final narrow in [false, true]) {
      for (final removed in [false, true]) {
        testWidgets(
          'deferred cross-book bookmark validates exact annotation (origin: $legacyOrigin, narrow: $narrow, removed: $removed)',
          (tester) async {
            late ReaderFixture f;
            late String originId, targetId;
            await runWorkerAction(tester, () async {
              f = await ReaderFixture.create(
                'text.pdf',
                windowControls: WindowControlService(
                  nativeWindow: HeaderWindow(),
                ),
              );
              originId = f.state.bookId!;
              final file =
                  await File(p.join(f.directory.path, 'Deferred target.pdf'))
                      .writeAsBytes([
                        ...await File('test/fixtures/text.pdf').readAsBytes(),
                        ...'\n% deferred target publication\n'.codeUnits,
                      ]);
              final workspace = f.container.read(
                workspaceControllerProvider.notifier,
              );
              final original = f.reader.book!;
              await workspace.createCollection(
                'Deferred navigation collection',
              );
              await workspace.addBooks([original.path, file.path]);
              targetId = f.container
                  .read(workspaceControllerProvider)
                  .books
                  .firstWhere((b) => b.id != originId)
                  .id;
              await f.store.execute(
                InsertAnnotation(
                  ReadingAnnotation({
                    'id': 'annotation-deferred-crossbook',
                    'bookId': targetId,
                    'annotationKind': 'bookmark',
                    'text': '',
                    'note': 'pending passage',
                    'reference': 'Page 3',
                    'anchor': {'page': 2},
                    'color': 'yellow',
                    'created': 1,
                  }),
                ),
              );
              await workspace.loadBook(originId, activate: true);
            });
            try {
              await mountHeaderApplication(
                tester,
                f,
                '/$legacyOrigin/$originId',
              );
              tester.view.physicalSize = Size(narrow ? 540 : 1200, 850);
              await tester.pumpAndSettle();
              await runWorkerAction(
                tester,
                () => f.searchController.open(
                  category: BookSearchCategory.bookmarks,
                  query: 'pending passage',
                  scope: const BookSearchScope.all(),
                ),
              );
              await tester.tap(
                find.byKey(ValueKey('$targetId:annotation-deferred-crossbook')),
              );
              // Initialization begins before the native open request. Deliver
              // readiness only after the mock owns the new renderer session.
              await pumpUntilWorker(
                tester,
                () =>
                    f.state.bookId == targetId &&
                    f.state.phase == 'initializing' &&
                    f.session == f.reader.sessionId,
                settle: false,
              );
              expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
              if (removed) {
                await runWorkerAction(
                  tester,
                  () => f.notes.deleteAnnotation(
                    'annotation-deferred-crossbook',
                    confirm: () async => true,
                  ),
                  settle: false,
                );
              }
              await runWorkerAction(tester, () async {
                await f.event('ready');
                await f.event('opened');
              }, settle: false);
              // A cancelled deferred activation republishes changed repository
              // rows after its debounce, using the real storage worker.
              await tester.pump(const Duration(milliseconds: 150));
              await pumpUntilWorker(
                tester,
                () => f.state.ready && !f.search.loading,
              );
              final jumps = f.dispatches
                  .where((d) => d['action'] == 'goto')
                  .toList();
              if (removed) {
                expect(jumps, isEmpty);
              } else {
                expect(jumps, hasLength(1));
                expect(jumps.single['anchor'], {'page': 2});
              }
              expect(
                f.container
                    .read(appRouterProvider)
                    .routeInformationProvider
                    .value
                    .uri
                    .path,
                readingRoute(targetId),
              );
              expect(f.search.active, !narrow);
              expect(f.search.query, 'pending passage');
              expect(f.search.scope, const BookSearchScope.all());
              expect(tester.takeException(), isNull);
            } finally {
              await disposeHeaderApplication(tester, f);
            }
          },
        );
      }
    }
  }
}
