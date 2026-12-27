import '../library/data/library_store.dart';
import 'saved_search.dart';

export 'saved_search.dart';

extension RecordSearchOperations on ReadingDataStore {
  Future<bool> validateRecord(
    SavedSearch search, {
    required String bookId,
    String? annotationId,
    required String? sourceDigest,
  }) => execute(
    ValidateSearchResult(
      search,
      bookId,
      annotationId: annotationId,
      sourceDigest: sourceDigest,
    ),
  );
  Future<SavedSearchPage> searchRecords(
    SavedSearch search, {
    required String requestToken,
    required int limit,
    SearchCursor? cursor,
  }) => execute(
    SearchRecords(search, token: requestToken, limit: limit, cursor: cursor),
  );
}
