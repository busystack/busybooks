part of '../library_store.dart';

// Isolate.spawn shares code with its parent, so immutable requests and domain
// results can cross the port directly. No string dispatch or JSON envelopes.
typedef _Start = ({
  String root,
  bool external,
  SendPort ready,
  SendPort replies,
});

final class _Job {
  const _Job(this.id, this.request);
  final int id;
  final StoreRequest<Object?> request;
}

final class _Reply {
  const _Reply(this.id, this.revision, this.value, this.failure);
  final int id, revision;
  final Object? value;
  final ClassifiedFailure? failure;
}

enum _Cancel { current, preparation }

final class _CancelSearch {
  const _CancelSearch(this.token);
  final String token;
}

Future<void> _worker(_Start start) async {
  final commands = ReceivePort();
  final worker = _StoreSession(start.root, start.replies, start.external);
  try {
    await worker.db.initialize(worker.documents);
  } catch (error) {
    await worker.db.lock?.close();
    start.ready.send(_workerFailure('initialize', error));
    commands.close();
    return;
  }
  commands.listen(worker.receive);
  start.ready.send(commands.sendPort);
}

final class _IsolateStore implements ReadingDataStore {
  _IsolateStore._(
    this.root,
    this._isolate,
    this._commands,
    this._replies,
    this._documents,
  ) {
    _subscription = _replies.listen(_receive);
  }
  @override
  final String root;
  final DocumentAccess? _documents;
  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _replies;
  late final StreamSubscription<Object?> _subscription;
  final _pending = <int, void Function(_Reply)>{};
  final _progress = StreamController<WorkspaceProgress>.broadcast();
  final _changes = StreamController<int>.broadcast();
  int _searchRevision = 0;
  @override
  Stream<int> get changes => _changes.stream;
  @override
  int get searchRevision => _searchRevision;
  @override
  Stream<WorkspaceProgress> get progress => _progress.stream;
  int _serial = 0;
  Future<void>? _closing;

  static Future<ReadingDataStore> open(
    String root,
    DocumentAccess? documents,
  ) async {
    await Directory(root).create(recursive: true);
    final ready = ReceivePort(), replies = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<_Start>(_worker, (
        root: root,
        external: documents != null,
        ready: ready.sendPort,
        replies: replies.sendPort,
      ));
      final result = await ready.first;
      if (result is OperationFailure) throw result;
      return _IsolateStore._(
        root,
        isolate,
        result as SendPort,
        replies,
        documents,
      );
    } catch (_) {
      isolate?.kill();
      replies.close();
      rethrow;
    } finally {
      ready.close();
    }
  }

  void _receive(Object? message) {
    switch (message) {
      case _StageDocument():
        unawaited(message.run(_documents!));
      case _CancelDocument(:final directory):
        unawaited(_documents!.cancel(directory));
      case WorkspaceProgress():
        _progress.add(message);
      case _Reply(:final revision, :final id):
        if (revision != _searchRevision) {
          _searchRevision = revision;
          _changes.add(revision);
        }
        _pending.remove(id)?.call(message);
    }
  }

  @override
  Future<T> execute<T>(StoreRequest<T> request) {
    if (_closing != null) {
      return Future.error(
        OperationFailure(
          request.name,
          FailureKind.storage,
          'Reading data store is closed',
        ),
      );
    }
    final id = ++_serial;
    final result = Completer<T>();
    _pending[id] = (reply) {
      if (reply.failure case final failure?) {
        result.completeError(failure);
      } else {
        // The port erases the type. Check it once against the originating
        // request so a malformed reply fails its caller instead of hanging.
        try {
          result.complete(reply.value as T);
        } catch (error, trace) {
          result.completeError(error, trace);
        }
      }
    };
    try {
      _commands.send(_Job(id, request));
    } catch (error, trace) {
      _pending.remove(id);
      result.completeError(error, trace);
    }
    return result.future;
  }

  @override
  void cancel() => _commands.send(_Cancel.current);

  @override
  Future<void> cancelPreparation() async => _commands.send(_Cancel.preparation);

  @override
  Future<void> cancelRecordSearch(String token) async =>
      _commands.send(_CancelSearch(token));

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await execute(const _CloseStore());
    } catch (_) {
      _closing = null;
      rethrow;
    }
    await _subscription.cancel();
    _replies.close();
    await _progress.close();
    await _changes.close();
    _isolate.kill();
  }
}
