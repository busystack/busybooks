import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/data/reading_search.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';
import 'package:busybooks/src/search/saved_search.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

String bookId(int n) => n.toRadixString(16).padLeft(64, '0');
const collection = 'collection:11111111111111111111111111111111';
const otherCollection = 'collection:22222222222222222222222222222222';

Map<String, dynamic> annotation(int n, {String? note}) => {
  'kind': 'annotation',
  'id': 'annotation-record-$n',
  'bookId': bookId(n),
  'annotationKind': n.isEven ? 'bookmark' : 'highlight',
  'text': n.isEven ? '' : 'Quoted passage $n',
  'note': note ?? 'Stored private note $n',
  'reference': 'Chapter $n',
  'anchor': {'kind': 'pdf', 'page': n},
  'color': 'yellow',
  'created': n,
};

void main() {
  late Directory root;
  late ReadingDataStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('busybooks-search-');
    final initialized = await ReadingDataStore.open(root.path);
    await initialized.close();
    final database = sqlite3.open(p.join(root.path, 'reading-data.sqlite'));
    database.execute('PRAGMA foreign_keys=ON');
    database.execute('INSERT INTO collections VALUES(?,?,?)', [
      collection,
      'First',
      1,
    ]);
    database.execute('INSERT INTO collections VALUES(?,?,?)', [
      otherCollection,
      'Second',
      2,
    ]);
    final record = database.prepare(
      'INSERT INTO records(id,kind,book_id,json) VALUES(?,?,?,?)',
    );
    try {
      database.execute('BEGIN');
      for (var n = 1; n <= 350; n++) {
        record.execute([
          bookId(n),
          'book',
          null,
          jsonEncode({
            'kind': 'book',
            'id': bookId(n),
            'format': 'pdf',
            'title': 'Common title $n',
            'author': 'Author $n',
            'series': n == 1 ? 'Серия 漢字 Café' : '',
            'state': 'unread',
            'paths': ['/missing/original-$n.pdf'],
          }),
        ]);
        record.execute([
          'annotation-record-$n',
          'annotation',
          bookId(n),
          jsonEncode(annotation(n)),
        ]);
        database.execute(
          'INSERT INTO locations(book_id,path,status) VALUES(?,?,?)',
          [bookId(n), '/missing/original-$n.pdf', 'missing'],
        );
      }
      for (final c in [collection, otherCollection]) {
        for (var n = 1; n <= 3; n++) {
          database.execute('INSERT INTO memberships VALUES(?,?,?)', [
            c,
            bookId(n),
            n,
          ]);
        }
      }
      database.execute('INSERT INTO recent_resources VALUES(?,?,?)', [
        'book',
        bookId(1),
        1,
      ]);
      database.execute('COMMIT');
    } finally {
      record.close();
      database.close();
    }
    store = await ReadingDataStore.open(root.path);
    await store.execute(const LoadSnapshot());
  });

  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  Future<SavedSearchPage> search(
    BookSearchCategory category,
    String query, {
    String? bookId,
    String? collectionId,
    int limit = 100,
    String? requestToken,
    SearchCursor? cursor,
    List<SearchDraft> drafts = const [],
  }) {
    final scope = bookId != null
        ? BookSearchScope(BookSearchScopeKind.thisBook, id: bookId)
        : collectionId != null
        ? BookSearchScope(
            BookSearchScopeKind.currentCollection,
            id: collectionId,
          )
        : const BookSearchScope.all();
    return store.execute(
      SearchRecords(
        SavedSearch(category, query, scope, drafts),
        limit: limit,
        token: requestToken,
        cursor: cursor,
      ),
    );
  }

  Future<List<SavedMatch>> all(
    BookSearchCategory category,
    String query, {
    String? bookId,
    String? collectionId,
    int limit = 100,
    List<SearchDraft> drafts = const [],
  }) async {
    final result = <SavedMatch>[];
    SearchCursor? cursor;
    do {
      final page = await search(
        category,
        query,
        bookId: bookId,
        collectionId: collectionId,
        limit: limit,
        drafts: drafts,
        cursor: cursor,
      );
      result.addAll(page.results);
      if (!page.hasMore) break;
      cursor = page.cursor!;
    } while (true);
    return result;
  }

  test('unopened saved books, annotations and missing originals are independent of Recent and collections', () async {
    final before = await store.execute(const LoadSnapshot());
    final revision = store.searchRevision;
    final books = await all(BookSearchCategory.books, 'original-350.pdf');
    expect(books.single.book.id, bookId(350));
    final notes = await all(BookSearchCategory.annotations, 'private note 350');
    expect(notes.single.annotation!.id, 'annotation-record-350');
    expect(notes.single.book.title, 'Common title 350');
    expect(
      await all(BookSearchCategory.bookmarks, 'private note 350'),
      hasLength(1),
    );
    expect(await all(BookSearchCategory.books, 'СЕРИЯ'), hasLength(1));
    expect(await all(BookSearchCategory.books, '漢字'), hasLength(1));
    expect(await all(BookSearchCategory.books, 'CAFÉ'), hasLength(1));
    expect(await all(BookSearchCategory.books, 'Cafe'), isEmpty);
    expect(store.searchRevision, revision);
    final after = await store.execute(const LoadSnapshot());
    expect(
      after.recent.map((r) => (r.resourceId, r.opened)),
      before.recent.map((r) => (r.resourceId, r.opened)),
    );
    expect(
      after.collections.map((c) => (c.id, c.name, c.count)),
      before.collections.map((c) => (c.id, c.name, c.count)),
    );
    expect(after.moves, isEmpty);
  });

  test(
    'actual collection membership deduplicates and changes invalidate cursors',
    () async {
      final scoped = await all(
        BookSearchCategory.annotations,
        'private',
        collectionId: collection,
      );
      expect(scoped, hasLength(3));
      expect(
        await all(BookSearchCategory.annotations, 'private'),
        hasLength(350),
      );
      final first = await search(
        BookSearchCategory.books,
        'Common',
        collectionId: collection,
        limit: 1,
      );
      await store.execute(RemoveBook(collection, bookId(2)));
      expect(
        () => search(
          BookSearchCategory.books,
          'Common',
          collectionId: collection,
          cursor: first.cursor,
        ),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.code,
            'code',
            'searchStale',
          ),
        ),
      );
      expect(
        await all(
          BookSearchCategory.annotations,
          'private',
          collectionId: collection,
        ),
        hasLength(2),
      );
      expect(
        await all(
          BookSearchCategory.annotations,
          'private',
          collectionId: otherCollection,
        ),
        hasLength(3),
      );
      await store.execute(DeleteCollection(collection));
      expect(
        () => search(
          BookSearchCategory.books,
          'Common',
          collectionId: collection,
        ),
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.code,
            'code',
            'searchUnavailable',
          ),
        ),
      );
    },
  );

  test('drafts replace saved note matching and protected creations are deduplicated', () async {
    final edit = (
      source: ReadingAnnotation(annotation(1)),
      note: 'Unsaved replacement',
      creating: false,
    );
    final creation = (
      source: ReadingAnnotation({
        ...annotation(2),
        'id': 'annotation-failed-creation',
      }),
      note: 'Unsaved replacement',
      creating: true,
    );
    final drafts = [edit, creation];
    expect(
      await all(
        BookSearchCategory.annotations,
        'Stored private note 1',
        bookId: bookId(1),
        drafts: drafts,
      ),
      isEmpty,
    );
    expect(
      await all(BookSearchCategory.annotations, 'replacement', drafts: drafts),
      hasLength(2),
    );
    expect(
      await all(
        BookSearchCategory.annotations,
        'Stored private note 1',
        bookId: bookId(1),
      ),
      hasLength(1),
    );
    await store.execute(DeleteAnnotation('annotation-record-1'));
    expect(
      await all(BookSearchCategory.annotations, 'replacement', drafts: drafts),
      hasLength(1),
    );
    await store.execute(
      InsertAnnotation(
        ReadingAnnotation({
          ...annotation(2),
          'id': 'annotation-failed-creation',
          'note': 'Unsaved replacement',
        }),
      ),
    );
    expect(
      await all(BookSearchCategory.annotations, 'replacement', drafts: drafts),
      hasLength(1),
    );
    expect(await store.execute(LoadAnnotations(bookId(1))), isEmpty);
  });

  test('empty queries do not enumerate and batches bound records and results without truncating', () async {
    final empty = await search(BookSearchCategory.annotations, '');
    expect(empty.results, isEmpty);
    expect(empty.scanned, 0);
    expect(empty.hasMore, false);
    final first = await search(BookSearchCategory.books, 'Common', limit: 17);
    expect(first.results, hasLength(17));
    expect(first.hasMore, true);
    expect(first.scanned, lessThanOrEqualTo(256));
    expect(
      () => search(BookSearchCategory.books, 'Different', cursor: first.cursor),
      throwsA(
        isA<WorkspaceException>().having((e) => e.code, 'code', 'searchStale'),
      ),
    );
    final noMatches = await search(BookSearchCategory.annotations, 'absent');
    expect(noMatches.results, isEmpty);
    expect(noMatches.scanned, 256);
    expect(noMatches.hasMore, true);
    final results = await all(BookSearchCategory.books, 'Common', limit: 17);
    expect(results, hasLength(350));
    expect(results.map((r) => r.book.id).toSet(), hasLength(350));
  });

  test('annotation pages preserve order across owner batches and cursor boundaries', () async {
    for (final limit in [1, 31, 32, 33, 200]) {
      final hits = await all(
        BookSearchCategory.annotations,
        'Stored private',
        limit: limit,
      );
      expect(hits.map((hit) => hit.book.id), [
        for (var i = 1; i <= 350; i++) bookId(i),
      ]);
    }
  });

  test('activation validates exact record, scope, effective note and metadata, accepting its own Recent update', () async {
    final result = (await all(
      BookSearchCategory.annotations,
      'private note 2',
      collectionId: collection,
    )).single;
    Future<bool> validate({
      bool scoped = true,
      List<SearchDraft> drafts = const [],
    }) => store.execute(
      ValidateSearchResult(
        SavedSearch(
          BookSearchCategory.annotations,
          'private note 2',
          scoped
              ? const BookSearchScope(
                  BookSearchScopeKind.currentCollection,
                  id: collection,
                )
              : const BookSearchScope.all(),
          drafts,
        ),
        bookId(2),
        annotationId: 'annotation-record-2',
        sourceDigest: result.sourceDigest,
      ),
    );
    await store.execute(RecordVisit(WorkspaceKind.book, bookId(2)));
    expect(await validate(), isTrue);
    expect(
      await validate(
        drafts: [
          (
            source: ReadingAnnotation(annotation(2)),
            note: 'Changed',
            creating: false,
          ),
        ],
      ),
      isFalse,
    );
    await store.execute(RemoveBook(collection, bookId(2)));
    expect(await validate(), isFalse);
    await store.execute(DeleteAnnotation('annotation-record-2'));
    expect(await validate(scoped: false), isFalse);
  });

  test('request cancellation never cancels unrelated writes, and mutations publish revisions', () async {
    final changes = <int>[];
    final subscription = store.changes.listen(changes.add);
    try {
      // Queue the token behind an independent full scan. Send cancellation
      // immediately, before matcher construction lets a fast worker finish.
      final unrelated = search(BookSearchCategory.annotations, 'no matches');
      final pending = search(
        BookSearchCategory.annotations,
        'absent',
        requestToken: 'cancel-this-request',
      );
      final cancelled = store.cancelRecordSearch('cancel-this-request');
      final expectation = expectLater(
        pending,
        throwsA(
          isA<WorkspaceException>().having(
            (e) => e.code,
            'code',
            'searchCancelled',
          ),
        ),
      );
      await cancelled;
      expect((await unrelated).scanned, greaterThan(0));
      await store.execute(
        UpdateAnnotation(
          'annotation-record-1',
          NoteEdit('Saved after cancellation'),
          bookId: bookId(1),
        ),
      );
      await expectation;
      await Future<void>.delayed(Duration.zero);
      expect(changes, isNotEmpty);
      expect(
        (await all(
          BookSearchCategory.annotations,
          'Saved after cancellation',
        )).single.annotation!.id,
        'annotation-record-1',
      );
    } finally {
      await subscription.cancel();
    }
  });

  test('reading progress and unchanged renderer metadata do not restart repository search', () async {
    final first = await search(BookSearchCategory.books, 'Common', limit: 1);
    final revision = store.searchRevision;
    await store.execute(
      SaveReading.position(
        bookId(1),
        ReadingPosition(anchor: {'kind': 'pdf', 'page': 1}, progress: .2),
      ),
    );
    await store.execute(UpdateBook(bookId(1), BookAppearance({'size': 20})));
    await store.execute(
      UpdateBook(
        bookId(1),
        const BookProperties(
          title: 'Common title 1',
          author: 'Author 1',
          series: 'Серия 漢字 Café',
          seriesOrder: 0,
          cover: null,
          coverEdited: false,
        ),
      ),
    );
    await store.execute(RecordVisit(WorkspaceKind.book, bookId(1)));
    expect(store.searchRevision, revision);
    expect(
      (await search(
        BookSearchCategory.books,
        'Common',
        cursor: first.cursor,
        limit: 1,
      )).results,
      hasLength(1),
    );
    await store.execute(
      UpdateBook(
        bookId(1),
        const BookProperties(
          title: 'Renamed',
          author: 'Author 1',
          series: 'Серия 漢字 Café',
          seriesOrder: 0,
          cover: null,
          coverEdited: false,
        ),
      ),
    );
    expect(store.searchRevision, greaterThan(revision));
    expect(
      () => search(BookSearchCategory.books, 'Common', cursor: first.cursor),
      throwsA(
        isA<WorkspaceException>().having((e) => e.code, 'code', 'searchStale'),
      ),
    );
  });

  test('restore invalidates a cursor and an activation even when source bytes are equal', () async {
    final first = await search(
      BookSearchCategory.annotations,
      'private',
      limit: 1,
    );
    final result = first.results.single;
    final target = p.join(root.path, 'search-backup.busybooks');
    await store.execute(CreateBackup(target, preferences: <String, dynamic>{}));
    final revision = store.searchRevision;
    final changed = store.changes.first;
    await store.execute(RestoreBackup(target));
    expect(await changed, greaterThan(revision));
    expect(
      () => search(
        BookSearchCategory.annotations,
        'private',
        cursor: first.cursor,
      ),
      throwsA(
        isA<WorkspaceException>().having((e) => e.code, 'code', 'searchStale'),
      ),
    );
    expect(
      await store.execute(
        ValidateSearchResult(
          SavedSearch(
            BookSearchCategory.annotations,
            'private',
            const BookSearchScope.all(),
            const [],
          ),
          result.book.id,
          annotationId: result.annotation!.id,
          sourceDigest: result.sourceDigest,
        ),
      ),
      isFalse,
    );
    final refreshed = await all(BookSearchCategory.annotations, 'private');
    expect(refreshed, hasLength(350));
  });

  test('large notes return a small structured excerpt with original Unicode bounds', () async {
    final text = '${'📘' * 10000}Unique phrase${'文' * 10000}';
    await store.execute(
      UpdateAnnotation(
        'annotation-record-1',
        NoteEdit(text),
        bookId: bookId(1),
      ),
    );
    final result = (await all(
      BookSearchCategory.annotations,
      'unique phrase',
    )).single;
    final match = result.match;
    expect(match.range.start, 20000);
    expect(match.range.end, 20013);
    expect(match.text.length, lessThan(500));
    expect(result.annotation!.note.length, lessThan(500));
    expect(match.matched, 'Unique phrase');
    expect(match.truncated, true);
    expect(text.substring(match.range.start, match.range.end), 'Unique phrase');
    expect(
      (await store.execute(
        LoadAnnotation('annotation-record-1', bookId: bookId(1)),
      )).note,
      text,
    );
  });

  test('literal Unicode contract preserves original offsets without folding accents or whitespace', () {
    for (final (text, query, expected) in <(String, String, bool)>[
      ('a%_b.*', '%_', true),
      ('anything', '%', false),
      ('Catalog', 'cat', true),
      ('A B', ' ', true),
      ('AB', ' ', false),
      ('Café', 'CAFÉ', true),
      ('cafe\u0301', 'CAFÉ', false),
      ('cafe\u0301', 'e\u0301', true),
      ('СЛОВО', 'сло', true),
      ('漢字', '漢', true),
      ('📘𝔸', '📘', true),
      ('𐐀', '𐐨', true),
      ('Kſς', 'ksσ', true),
      ('İ', 'i', false),
      ('ß', 'ss', false),
    ]) {
      expect(
        ReadingSearchMatcher(query).first({'text': text}) != null,
        expected,
        reason: '$text / $query',
      );
    }
    final result = ReadingSearchMatcher('📘').first({'text': 'a📘b'})!;
    expect(result.start, 1);
    expect(result.end, 3);
    expect(
      ReadingSearchMatcher('aa').expression!
          .allMatches('aaaaa')
          .map((m) => m.start),
      [0, 2],
    );
  });
}
