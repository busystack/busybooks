import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/domain/publication_outline.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/search/book_search_widgets.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'iPad search reveals the start of a result taller than its viewport',
    (tester) async {
      const result = BookTextSearchResult('book', 'reader', {
        'excerpt':
            'First chapter. A library passage stays attached after typography '
            'changes. Read the next chapter to find another match.',
        'reference': 'Print page 17',
        'anchor': {'page': 0},
      });
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(3.2)),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 260,
                  height: 160,
                  child: BookSearchResultList(
                    results: const [result],
                    selected: 0,
                    generation: 0,
                    query: 'chapter',
                    groupActions: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final viewport = tester.getRect(
        find.byKey(const ValueKey('sidebar-search-results')),
      );
      final row = tester.getRect(find.byKey(ValueKey(result.identity)));
      expect(row.height, greaterThan(viewport.height));
      expect(row.top, closeTo(viewport.top, 1));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('Search and grouped Actions inset the entire row surface', (
    tester,
  ) async {
    final book = Book({
      'id': 'book',
      'title': 'Reference work',
      'format': 'pdf',
      'path': '/books/library.pdf',
    });
    final resources = [
      const BookTextSearchResult('book', 'session', {
        'text': 'Match',
        'anchor': {'page': 2},
      }),
      for (final kind in ['bookmark', 'highlight'])
        AnnotationSearchResult(
          ReadingAnnotation({
            'id': kind,
            'bookId': 'book',
            'annotationKind': kind,
            'anchor': {'page': 0},
            'text': 'Recorded passage',
            'reference': 'Page 1',
          }),
          'Note',
          book: book,
        ),
      const ChapterSearchResult(
        'book',
        PublicationOutlineNode(
          id: 'chapter',
          title: 'Introduction',
          depth: 0,
          children: [],
          destination: {'page': 0},
        ),
      ),
      BookMetadataSearchResult(book),
      RecentBookSearchResult(
        RecentResource({
          'resourceId': 'book',
          'resourceKind': 'book',
          'title': 'Former title',
          'path': '/books/library.pdf',
        }),
        title: 'New title',
      ),
    ];
    final action = BookActionSearchResult(
      BusyBooksCommandCatalog.metadata[BusyBooksCommandIds.open]!,
      'Open Book',
      category: 'Workspace',
      enabled: true,
    );
    for (final (results, grouped) in [
      (resources, false),
      ([action], true),
    ]) {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: BusyBooksSizes.sidebarWidth,
                height: 580,
                child: BookSearchResultList(
                  results: results,
                  selected: 0,
                  generation: 0,
                  query: '',
                  groupActions: grouped,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final result in results) {
        final row = find.byKey(ValueKey(result.identity));
        final surface = find
            .descendant(of: row, matching: find.byType(Material))
            .first;
        expect(tester.getRect(surface).left, BusyBooksInsets.sidebarList.left);
        expect(
          tester.getRect(surface).right,
          BusyBooksSizes.sidebarWidth - BusyBooksInsets.sidebarList.right,
        );
      }
      if (!grouped) {
        expect(find.text('New title', findRichText: true), findsOneWidget);
        expect(find.text('Former title', findRichText: true), findsNothing);
      }
      expect(tester.takeException(), isNull);
    }
  });

  test(
    'metadata rows retain matches in historical paths and clipped fields',
    () {
      final owner = Book({
        'id': 'owner',
        'title': 'Short display title',
        'author': 'Author',
        'format': 'pdf',
        'path': '/current/book.pdf',
      });
      final historical = BookMetadataSearchResult(
        owner,
        excerpt: '/old/retained_%.*.pdf',
      );
      expect(
        bookMetadataSearchContext(historical, 'retained_%.*'),
        contains('/old/retained_%.*.pdf'),
      );
      final clipped = BookMetadataSearchResult(
        owner,
        excerpt: '…Unicode 東京 at the end…',
      );
      expect(
        bookMetadataSearchContext(clipped, '東京'),
        contains('Unicode 東京 at the end'),
      );
      expect(
        bookMetadataSearchContext(clipped, 'Author'),
        isNot(contains('Unicode 東京')),
      );
    },
  );
}
