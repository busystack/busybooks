import 'dart:io';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/reading/domain/publication_outline.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/reader_fixture.dart';
import '../../support/session_books.dart';

void main() {
  test(
    'visiting twelve PDFs never accumulates outlines in the collection',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.reader.close();
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        WorkspaceState snapshot() =>
            f.container.read(workspaceControllerProvider);
        final members = await prepareSessionCollection(
          f.container,
          f.directory,
          await File('test/fixtures/text.pdf').readAsBytes(),
        );

        void expectCatalogOnly() {
          final state = snapshot();
          expect(state.stagedBook, isNull);
          expect(state.readingData, hasLength(collectionMembers));
          for (final book in [
            ...state.workspace!.books,
            ...state.readingData.values,
          ]) {
            expect(book.details.outline, isNull, reason: book.id);
            expect(book.details.pageLabels, isEmpty, reason: book.id);
          }
        }

        expect(snapshot().openedBook, isNull);
        expectCatalogOnly();
        for (final member in members) {
          await workspace.openBook(member);
          final active = snapshot().openedBook!;
          expect(active.id, member.id);
          expect(active.details.outline, hasLength(collectionChapters));
          expect(active.details.pageLabels, hasLength(collectionChapters));
          expectCatalogOnly();
        }
        await workspace.closeWorkspace();
        expect(snapshot().readingData, isEmpty);
        expect(snapshot().openedBook, isNull);
        expect(snapshot().stagedBook, isNull);
        final first = await workspace.service.loadBook(members.first.id);
        expect(first.details.outline, hasLength(collectionChapters));
        expect(first.details.pageLabels, hasLength(collectionChapters));
      } finally {
        await f.dispose();
      }
    },
  );

  test(
    'a collection keeps chapter and label payloads only for the current member',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.reader.close();
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        WorkspaceState snapshot() =>
            f.container.read(workspaceControllerProvider);
        await workspace.createCollection('Shelf');
        await workspace.addBooks([
          for (final name in ['text.pdf', 'mixed-pages.pdf', 'reflowable.epub'])
            p.absolute('test/fixtures/$name'),
        ]);
        final members = snapshot().books;
        expect(members, hasLength(3));
        final metadata = PublicationMetadata(
          labels: ['i', 'ii'],
          outline: [
            for (var i = 0; i < 64; i++)
              {'id': 'n$i', 'label': 'Chapter $i', 'depth': 0, 'href': '0'},
          ],
        );
        for (final member in members) {
          await workspace.service.updateBook(member.id, metadata);
        }
        await workspace.refreshWorkspace();
        for (final member in [...members, members.first]) {
          await workspace.openBook(member);
          final state = snapshot();
          expect(state.openedBook!.details.outline, hasLength(64));
          expect(state.bookById(member.id)!.details.pageLabels, ['i', 'ii']);
          for (final other in state.books.where((b) => b.id != member.id)) {
            expect(state.bookById(other.id)!.details.outline, isNull);
            expect(state.bookById(other.id)!.details.pageLabels, isEmpty);
          }
          expect(
            state.books.map((b) => b.membershipOrder),
            members.map((b) => b.membershipOrder),
          );
          await workspace.setReadingStatus(member.id, ReadingStatus.finished);
        }
        expect(
          snapshot().books.every(
            (b) => b.reading.status == ReadingStatus.finished,
          ),
          isTrue,
        );
        await workspace.loadBook(members[1].id);
        expect(snapshot().openedBook!.details.outline, hasLength(64));
        await workspace.loadBook(members.last.id, activate: true);
        expect(snapshot().bookById(members[1].id)!.details.outline, isNull);
        expect(snapshot().bookById(members.first.id)!.details.outline, isNull);
        expect(snapshot().openedBook!.details.outline, hasLength(64));
      } finally {
        await f.dispose();
      }
    },
  );

  test(
    'book session resources stabilize across sixty distinct publications',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.reader.close();
        final workspace = f.container.read(
          workspaceControllerProvider.notifier,
        );
        final router = f.container.read(appRouterProvider);
        final bytes = await File('test/fixtures/text.pdf').readAsBytes();
        // Keep allocation sampling in tools/book_session_memory_probe.dart.
        // A test can assert ownership deterministically on every visit.
        int sidebars() =>
            f.container.allProviders(family: bookSidebarProvider).length;

        String? firstId;
        BookSearchController? firstSearch;
        BookSearchResult? firstResult;
        int? firstGeneration;
        BookSearchController? lastSearch;
        for (var index = 0; index < 60; index++) {
          final file = await sessionPdf(f.directory, bytes, index);
          final id = (await workspace.openPath(file.path)).books.single.id;
          firstId ??= id;
          await workspace.saveAnnotation(
            ReadingAnnotation.create(
              id: 'annotation-visit-$index',
              bookId: id,
              kind: AnnotationKind.bookmark,
              anchor: const {'page': 0},
              note: 'x' * 100000,
              created: index,
            ),
          );
          final snapshot = f.container.read(workspaceControllerProvider);
          expect(snapshot.readingData.length, lessThanOrEqualTo(2));
          expect(snapshot.annotations.length, lessThanOrEqualTo(2));
          router.go('/notebook/$id');
          final sidebar = f.container.read(bookSidebarProvider(id).notifier);
          sidebar.publication(
            outline: PublicationOutline.fromRecords([
              for (var chapter = 0; chapter < 300; chapter++)
                {
                  'id': 'chapter:$index:$chapter',
                  'label': 'Book $index chapter $chapter',
                  'href': 'chapter-$chapter.xhtml',
                  'depth': 0,
                },
            ], pdf: false),
            status: 'ready',
            pages: 300,
            labels: List.generate(300, (page) => '$page'),
          );
          final search = f.container.read(bookSearchSessionProvider.notifier);
          firstSearch ??= search;
          lastSearch = search;
          await search.open(
            category: BookSearchCategory.chapters,
            query: 'chapter',
          );
          await waitForReader(
            () => !f.container.read(bookSearchSessionProvider).loading,
          );
          expect(
            f.container.read(bookSearchSessionProvider).results,
            hasLength(100),
          );
          expect(f.container.read(bookSearchSessionProvider).hasMore, true);
          firstResult ??= f.container
              .read(bookSearchSessionProvider)
              .results
              .first;
          firstGeneration ??= f.container
              .read(bookSearchSessionProvider)
              .generation;
          await f.container.pump();
          expect(sidebars(), 1);
          expect(search, same(firstSearch));
        }
        expect(firstSearch!.accepts(firstResult!, firstGeneration!), false);
        lastSearch!.query('pending debounce at close');
        await workspace.closeWorkspace();
        expect(
          f.container.read(workspaceControllerProvider).readingData,
          isEmpty,
        );
        expect(
          f.container.read(workspaceControllerProvider).annotations,
          isEmpty,
        );
        router.go('/');
        await f.container.pump();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(f.container.exists(bookSearchSessionProvider), isTrue);
        expect(f.container.read(bookSearchSessionProvider).active, false);
        expect(f.container.read(bookSearchSessionProvider).results, isEmpty);
        expect(sidebars(), 0);
        // The window session has one reader event subscription, independent of
        // the number of books visited. It retains no previous renderer/results.
        expect(f.reader.events.hasListener, true);
        await workspace.loadBook(firstId!, activate: true);
        expect(
          f.container
              .read(workspaceControllerProvider)
              .annotations
              .single
              .note
              .length,
          100000,
        );
        router.go('/notebook/$firstId');
        expect(
          identical(
            f.container.read(bookSearchSessionProvider.notifier),
            firstSearch,
          ),
          true,
        );
      } finally {
        await f.dispose();
      }
    },
  );
}
