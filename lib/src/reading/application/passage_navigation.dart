import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;

import '../../library/domain/book.dart';
import '../../library/domain/immutable_json.dart';
import 'reader_session.dart';

enum AnnotationOpenOutcome {
  activated,
  unresolved,
  geometryUnavailable,
  deleted,
  cancelled,
  superseded,
  sessionChanged;

  bool get recoverable => this == unresolved || this == geometryUnavailable;
}

final class AnnotationOpenRequest {
  AnnotationOpenRequest._(
    this.id,
    this.annotation,
    this.editing,
    this._ownsRoute,
  );

  final int id;
  final ReadingAnnotation annotation;
  final bool editing;
  final bool Function() _ownsRoute;
  final _finished = Completer<AnnotationOpenOutcome>();
  final _geometry = Completer<Map<String, dynamic>>();
  String? _session;
  bool deferred = false;

  Future<AnnotationOpenOutcome> get finished => _finished.future;

  void finish(AnnotationOpenOutcome outcome) {
    if (!_finished.isCompleted) _finished.complete(outcome);
  }
}

/// One passage activation, claimed by exactly one publication opening. The
/// source validator remains live until dispatch, including across route handoff.
class ReaderJumpRequest {
  ReaderJumpRequest._(
    this.bookId,
    Map<String, dynamic> anchor,
    this._isCurrent,
    this._validate,
    this._annotation,
    this._onReleased,
  ) : _anchor = immutableJson(anchor);

  final String bookId;
  final Map<String, dynamic> _anchor;
  final bool Function()? _isCurrent;
  final Future<bool> Function()? _validate;
  final AnnotationOpenRequest? _annotation;
  final VoidCallback _onReleased;
  final _finished = Completer<void>();
  int? _openingRevision;
  String? _session;
  bool _consuming = false;
  Future<void> get finished => _finished.future;
  bool get _live => !_finished.isCompleted && (_isCurrent?.call() ?? true);
  void cancel([
    AnnotationOpenOutcome outcome = AnnotationOpenOutcome.cancelled,
  ]) {
    if (_finished.isCompleted) return;
    _annotation?.finish(outcome);
    _onReleased();
    _finished.complete();
  }
}

/// Coordinates deferred jumps and annotation geometry for one opening.
/// The source and renderer must still be current at the point of dispatch.
final class PassageNavigation {
  PassageNavigation(
    this.host, {
    required this.findAnnotation,
    required this.dispatch,
    required this.emit,
  });
  final ReaderSession host;
  final ReadingAnnotation? Function(ReadingAnnotation) findAnnotation;
  final Future<void> Function(
    String,
    Map<String, dynamic>, {
    bool Function()? isCurrent,
    Future<bool> Function()? validateNavigation,
  })
  dispatch;
  final void Function(Map<String, dynamic>) emit;
  (String, int)? _annotationActivation;

  ReaderJumpRequest? _pendingJump;
  AnnotationOpenRequest? _annotationRequest;
  int _annotationRequestId = 0;

  AnnotationOpenRequest beginAnnotationOpen(
    ReadingAnnotation annotation, {
    required bool editing,
    required bool Function() ownsRoute,
  }) {
    cancelAnnotation(AnnotationOpenOutcome.superseded);
    return _annotationRequest = AnnotationOpenRequest._(
      ++_annotationRequestId,
      annotation,
      editing,
      ownsRoute,
    );
  }

  void cancelAnnotation(
    AnnotationOpenOutcome outcome, {
    AnnotationOpenRequest? except,
  }) {
    // A search can request annotation geometry before its book is opened.
    // Only that exact, as yet unbound request may cross a reader close.
    if (except != null &&
        identical(_annotationRequest, except) &&
        except._session == null &&
        !except._finished.isCompleted) {
      return;
    }
    _annotationRequest?.finish(outcome);
    _annotationRequest = null;
  }

  bool ownsAnnotationRecovery(AnnotationOpenRequest request) =>
      host.mounted &&
      identical(_annotationRequest, request) &&
      request._ownsRoute() &&
      (request._session == null || request._session == host.sessionId) &&
      findAnnotation(request.annotation) != null;

  Future<void> activateAnnotation(
    AnnotationOpenRequest request, {
    required bool Function() isCurrent,
    Future<bool> Function()? validateNavigation,
  }) async {
    final session = host.sessionId;
    request._session = session;
    bool current() =>
        host.mounted &&
        identical(_annotationRequest, request) &&
        !request._finished.isCompleted &&
        session == host.sessionId &&
        request._ownsRoute() &&
        isCurrent();
    if (!current() || !host.interactive) {
      request.finish(AnnotationOpenOutcome.cancelled);
      return;
    }
    try {
      await dispatch(
        'activateAnnotation',
        {'id': request.annotation.id, 'request': request.id},
        isCurrent: () => current() && host.interactive,
        validateNavigation: validateNavigation,
      );
      final result = await Future.any<Map<String, dynamic>?>([
        request._geometry.future,
        request.finished.then((_) => null),
      ]).timeout(const Duration(seconds: 8), onTimeout: () => null);
      if (request._finished.isCompleted) return;
      if (session != host.sessionId) {
        request.finish(AnnotationOpenOutcome.sessionChanged);
      } else if (!current() ||
          (validateNavigation != null && !await validateNavigation()) ||
          !current()) {
        request.finish(AnnotationOpenOutcome.cancelled);
      } else if (findAnnotation(request.annotation) case final annotation?) {
        final rect = selectionRect(host.viewport, result?['rect']);
        final activation = result?['activation'];
        switch (result?['outcome']) {
          case 'activated'
              when rect != null &&
                  rect.isFinite &&
                  rect.overlaps(host.viewport) &&
                  activation is int &&
                  activation > 0 &&
                  host.interactive:
            if (_annotationActivation case (final owner, final revision)
                when owner == session && revision >= activation) {
              request.finish(AnnotationOpenOutcome.superseded);
              return;
            }
            _annotationActivation = (session, activation);
            emit({
              'type': 'annotationPopover',
              'annotation': annotation,
              'session': session,
              'activation': activation,
              'editing': request.editing,
              'rect': rect,
              'sourceRect': result?['rect'],
            });
            request.finish(AnnotationOpenOutcome.activated);
          case 'unresolved':
            request.finish(AnnotationOpenOutcome.unresolved);
          case 'superseded':
            request.finish(AnnotationOpenOutcome.superseded);
          default:
            request.finish(AnnotationOpenOutcome.geometryUnavailable);
        }
      } else {
        request.finish(AnnotationOpenOutcome.deleted);
      }
    } catch (_) {
      request.finish(AnnotationOpenOutcome.cancelled);
      rethrow;
    }
  }

  ReaderJumpRequest deferJump({
    required String bookId,
    required Map<String, dynamic> anchor,
    bool useCurrentOpening = false,
    bool Function()? isCurrent,
    Future<bool> Function()? validate,
    AnnotationOpenRequest? annotation,
    VoidCallback? onReleased,
  }) {
    _pendingJump?.cancel(AnnotationOpenOutcome.superseded);
    if (annotation != null) annotation.deferred = true;
    late final ReaderJumpRequest request;
    request = ReaderJumpRequest._(
      bookId,
      anchor,
      isCurrent,
      validate,
      annotation,
      () {
        if (identical(_pendingJump, request)) _pendingJump = null;
        onReleased?.call();
      },
    );
    _pendingJump = request;
    // A retained ready reader can be waiting for its measured pane to become
    // visible. Bind it, and already-loading readers, to this exact opening.
    if (host.snapshot.bookId == bookId &&
        !host.suspended &&
        host.snapshot.error == null &&
        (host.snapshot.ready && useCurrentOpening ||
            const [
              'verifying',
              'initializing',
              'opening',
            ].contains(host.snapshot.phase))) {
      request._openingRevision = host.openingRevision;
      if (host.snapshot.phase != 'verifying') request._session = host.sessionId;
    }
    if (host.snapshot.bookId == bookId &&
        host.snapshot.error != null &&
        !host.suspended) {
      request.cancel(AnnotationOpenOutcome.geometryUnavailable);
    }
    return request;
  }

  void claim(String id, int revision) {
    final request = _pendingJump;
    if (request == null) return;
    if (!request._live ||
        request.bookId != id ||
        request._openingRevision != null) {
      request.cancel();
    } else {
      request._openingRevision = revision;
    }
  }

  Future<void> consume(String id, int revision) async {
    final request = _pendingJump;
    if (request == null || request._consuming) return;
    // An old surface's visibility can finish while the target is preparing.
    // Only the opening that claimed this request may consume or abandon it.
    if (request.bookId != id ||
        request._openingRevision == null ||
        request._session == null) {
      return;
    }
    final session = host.sessionId;
    bool owned() =>
        host.mounted &&
        identical(_pendingJump, request) &&
        request._live &&
        request.bookId == id &&
        host.snapshot.bookId == id &&
        request._openingRevision == revision &&
        host.openingRevision == revision &&
        request._session == session &&
        host.sessionId == session &&
        host.snapshot.error == null &&
        !host.suspended;
    if (!owned()) {
      request.cancel();
      return;
    }
    // Visibility can settle after opened, especially after a narrow dismissal.
    // Keep the intent until the owned surface becomes interactive.
    if (!host.interactive) return;
    request._consuming = true;
    try {
      if (request._validate != null && !await request._validate()) return;
      if (!owned() || !host.interactive) return;
      if (request._annotation case final annotation?) {
        await activateAnnotation(
          annotation,
          isCurrent: owned,
          validateNavigation: request._validate,
        );
      } else {
        await dispatch(
          'goto',
          {'anchor': request._anchor},
          isCurrent: () => owned() && host.interactive,
          validateNavigation: request._validate,
        );
      }
    } finally {
      request.cancel();
    }
  }

  void cancelJump([
    AnnotationOpenOutcome outcome = AnnotationOpenOutcome.cancelled,
  ]) => _pendingJump?.cancel(outcome);

  void cancelOpening(int revision) {
    if (_pendingJump?._openingRevision == revision) cancelJump();
  }

  void bind(int revision) {
    if (_pendingJump?._openingRevision == revision) {
      _pendingJump?._session = host.sessionId;
    }
  }

  void openingFailed(String? id) {
    if (_pendingJump?.bookId == id) {
      cancelJump(AnnotationOpenOutcome.geometryUnavailable);
    }
  }

  void prepareOpening(String id, {required bool force}) {
    final annotation = _annotationRequest;
    if (annotation != null &&
        (annotation.annotation.bookId != id ||
            annotation._session != null &&
                (force || host.snapshot.bookId != id))) {
      cancelAnnotation(AnnotationOpenOutcome.sessionChanged);
    }
  }

  void acceptGeometry(Map<String, dynamic> msg) {
    final request = _annotationRequest;
    if (request != null &&
        msg['request'] == request.id &&
        msg['id'] == request.annotation.id &&
        request._session == host.sessionId &&
        !request._geometry.isCompleted) {
      request._geometry.complete(msg);
    }
  }

  bool acceptTap(
    Map<String, dynamic> event,
    Iterable<ReadingAnnotation> annotations,
    void Function(ReadingAnnotation, Object?) showMenu,
  ) {
    final a = annotations
        .where(
          (a) =>
              a.id == event['id'] ||
              a.anchor['cfi'] == event['cfi'] && event['cfi'] != null,
        )
        .firstOrNull;
    if (a != null) {
      final rect = selectionRect(host.viewport, event['rect']);
      final activation = event['activation'];
      if (activation is int &&
          activation > 0 &&
          rect != null &&
          rect.isFinite &&
          rect.overlaps(host.viewport)) {
        final previous = _annotationActivation;
        if (previous?.$1 == host.sessionId && previous!.$2 >= activation) {
          return false;
        }
        cancelAnnotation(AnnotationOpenOutcome.superseded);
        _annotationActivation = (host.sessionId, activation);
        emit({
          'type': 'annotationPopover',
          'annotation': a,
          'session': host.sessionId,
          'activation': activation,
          'rect': rect,
          'sourceRect': event['rect'],
        });
      } else {
        showMenu(a, event['rect']);
      }
    }

    return true;
  }

  bool updateGeometry(Map<String, dynamic> event) {
    if (_annotationActivation != (host.sessionId, event['activation'])) {
      return false;
    }
    emit({
      'type': 'annotationPopoverGeometry',
      'session': host.sessionId,
      'activation': event['activation'],
      'annotationId': event['id'],
      'rect': selectionRect(host.viewport, event['rect']),
    });

    return true;
  }

  bool ownsAnnotationActivation(String session, int activation) =>
      session == host.sessionId &&
      _annotationActivation == (session, activation) &&
      host.interactive;
}
