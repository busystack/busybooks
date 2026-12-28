import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/workspace/workspace_model.dart';

/// Test gates override only the operation they need to delay or reject.
class ForwardingStore implements ReadingDataStore {
  ForwardingStore(this.inner);
  final ReadingDataStore inner;
  @override
  String get root => inner.root;
  @override
  Stream<WorkspaceProgress> get progress => inner.progress;
  @override
  Stream<int> get changes => inner.changes;
  @override
  int get searchRevision => inner.searchRevision;
  @override
  Future<T> execute<T>(StoreRequest<T> request) => inner.execute(request);
  @override
  void cancel() => inner.cancel();
  @override
  Future<void> cancelPreparation() => inner.cancelPreparation();
  @override
  Future<void> cancelRecordSearch(String token) =>
      inner.cancelRecordSearch(token);
  @override
  Future<void> close() => inner.close();
}
