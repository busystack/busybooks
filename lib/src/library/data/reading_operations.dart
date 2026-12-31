import '../domain/book.dart';
import 'library_store.dart';
import 'publication_descriptor.dart';

export 'publication_descriptor.dart';

extension ReadingOperations on ReadingDataStore {
  Future<PreparedPublication> preparePublication(
    String bookId,
    BookSource source, {
    required bool force,
  }) => execute(
    PreparePublication(
      bookId,
      source.path,
      validationToken: source.validationToken,
      force: force,
    ),
  );
  Future<String?> coverFromFile(String path) => execute(CoverFromFile(path));
  Future<String?> coverFromData(String data) => execute(CoverFromData(data));

  Future<void> exportBook(
    Book book,
    String path, {
    required bool original,
    required bool overwrite,
  }) => original
      ? execute(
          ExportOriginal(
            book.id,
            path,
            source: book.path,
            overwrite: overwrite,
          ),
        )
      : execute(ExportMarkdown(book.id, path, overwrite: overwrite));

  Future<void> backup(
    String path, {
    required Map<String, dynamic> preferences,
    required bool overwrite,
  }) => execute(
    CreateBackup(path, preferences: preferences, overwrite: overwrite),
  );
  Future<void> validateBackup(String path) => execute(ValidateBackup(path));

  Future<void> restore(String path) async {
    await execute(RestoreBackup(path));
  }

  Future<RestoredPreferences?> pendingPreferences() =>
      execute(const PendingPreferences());
  Future<void> acknowledgePreferences(String? id) =>
      execute(AcknowledgePreferences(id));
}
