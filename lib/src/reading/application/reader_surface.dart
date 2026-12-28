import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show AsyncCallback;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'reader_session.dart';
import 'reader_transport.dart';

/// Coordinates native bounds, modal coverage and PDF layout. A surface can
/// only be revealed after the current session acknowledges its viewport.
final class ReaderSurface {
  ReaderSurface(
    this.host, {
    required this.menuOpen,
    required this.feedback,
    required this.setVisible,
    required this.setFrame,
    required this.reconcile,
    required this.onInteractive,
    required this.sendLayout,
  });
  final ReaderPresentationHost host;
  final bool Function() menuOpen;
  final void Function(Object?) feedback;
  final void Function(bool) setVisible;
  final void Function(ui.Image?) setFrame;
  final Future<bool> Function(bool Function()) reconcile;
  final Future<void> Function(String, int) onInteractive;
  final Future<void> Function(Map<String, dynamic>, bool Function()) sendLayout;

  Rect _viewport = Rect.zero;
  Rect get viewport => _viewport;
  Future<void>? get pendingViewport => _viewportSettled?.future;

  void dispose() {
    _modalImage?.dispose();
    _modalImage = null;
    invalidateLayoutVisibility();
  }

  void acknowledge(Map<String, dynamic> msg) {
    final pending = _layoutVisibilityResults[msg['request']];
    if (pending != null &&
        msg['revision'] == pending.revision &&
        msg['visible'] == pending.visible &&
        !pending.result.isCompleted) {
      if (msg['message'] is String) {
        pending.result.completeError(StateError(msg['message'] as String));
      } else {
        pending.result.complete();
      }
    }
  }

  bool get interactive =>
      _modalOwners.isEmpty &&
      host.snapshot.ready &&
      host.snapshot.surfaceVisible &&
      _hasViewport &&
      host.snapshot.error == null &&
      host.routeVisible &&
      _workspaceVisible &&
      !host.suspended;
  bool _workspaceVisible = true;
  Future<void> setWorkspaceVisible(bool value) {
    if (!value) {
      _workspaceVisible = false;
      return invalidateViewport();
    }
    _workspaceVisible = value;
    return applyVisibility();
  }

  /// A geometry transaction hides native pixels without changing the content
  /// focus intent. Pane/chrome handoffs invalidate that intent separately.
  Future<void> invalidateViewport() {
    _viewportRevision++;
    _viewportSession = null;
    return applyVisibility();
  }

  bool get hasCurrentViewport => _hasViewport;

  Completer<void>? _viewportSettled;
  int _viewportRevision = 0;
  String? _viewportSession;
  Rect? _acknowledgedViewport;
  bool get _hasViewport =>
      _viewportSession == host.sessionId &&
      _acknowledgedViewport == viewport &&
      viewport.width > 0 &&
      viewport.height > 0;

  /// Native bounds must acknowledge the current measured pane before reveal.
  /// The caller owns its widget/layout lifetime; the controller owns renderer
  /// replacement and rejects a late acknowledgement from either owner.
  Future<bool> updateViewport(
    Rect rect, {
    required String bookId,
    bool Function()? isCurrent,
  }) async {
    if (!rect.isFinite || rect.isEmpty || host.snapshot.bookId != bookId) {
      return false;
    }
    final revision = ++_viewportRevision, session = host.sessionId;
    bool current() =>
        host.mounted &&
        revision == _viewportRevision &&
        session == host.sessionId &&
        host.snapshot.bookId == bookId &&
        (isCurrent?.call() ?? true);
    if (!current()) return false;
    final settled = Completer<void>();
    _viewportSettled = settled;
    try {
      if (menuOpen() && rect != _viewport) {
        await host.dismissReaderControls(restoreFocus: false);
        if (!current()) return false;
      }
      // Hide before submitting a changed allocation. The source focus intent
      // and desired visibility survive; only this acknowledgement may reveal.
      _viewportSession = null;
      await applyVisibility();
      if (!current()) return false;
      _viewport = rect;
      await readerChannel.invokeMethod<void>('bounds', {
        'x': rect.left,
        'y': rect.top,
        'width': rect.width,
        'height': rect.height,
      });
      if (!current()) return false;
      _acknowledgedViewport = rect;
      _viewportSession = session;
      host.events.add({'type': 'annotationViewport', 'session': session});
      await applyVisibility();
      if (current()) feedback(null);
      return current();
    } catch (error) {
      if (current()) {
        feedback(error);
      }
      return false;
    } finally {
      settled.complete();
      if (identical(_viewportSettled, settled)) _viewportSettled = null;
    }
  }

  final _modalOwners = <Object>{};
  Future<void>? _modalPreparation;
  Future<void>? _modalRelease;
  ui.Image? _modalImage;
  bool _modalFramePainted = false;
  (String, int)? _modalReturnFocus;

  Future<AsyncCallback> coverForModal() async {
    while (_modalRelease != null) {
      await _modalRelease;
    }
    final owner = Object();
    _modalOwners.add(owner);
    try {
      await (_modalPreparation ??= _prepareModalFrame());
    } catch (_) {
      await _releaseModal(owner);
      rethrow;
    }
    var released = false;
    return () async {
      if (released) return;
      released = true;
      await _releaseModal(owner);
    };
  }

  Future<void> _releaseModal(Object owner) async {
    _modalOwners.remove(owner);
    if (_modalOwners.isNotEmpty || !host.mounted) return;
    _modalPreparation = null;
    final operation = _restoreModalSurface();
    _modalRelease = operation;
    try {
      await operation;
    } finally {
      if (identical(_modalRelease, operation)) _modalRelease = null;
    }
  }

  Future<void> _restoreModalSurface() async {
    _modalFramePainted = false;
    await applyVisibility();
    if (!host.mounted) return;
    final image = _modalImage;
    _modalImage = null;
    setFrame(null);
    final restore = _modalReturnFocus;
    _modalReturnFocus = null;
    await WidgetsBinding.instance.endOfFrame;
    image?.dispose();
    if (host.mounted &&
        restore != null &&
        restore.$1 == host.sessionId &&
        restore.$2 == host.focusRevision &&
        interactive) {
      await host.focusPublication(
        isCurrent: () =>
            host.mounted &&
            restore.$1 == host.sessionId &&
            restore.$2 == host.focusRevision &&
            interactive,
      );
    }
  }

  Future<void> _prepareModalFrame() async {
    final session = host.sessionId, id = host.snapshot.bookId;
    if (host.snapshot.ready && host.snapshot.surfaceVisible && id != null) {
      final focused = await host.nativeContentHasFocus();
      final bytes = await readerChannel.invokeMethod<Uint8List>('capture');
      if (!host.mounted ||
          session != host.sessionId ||
          id != host.snapshot.bookId) {
        return;
      }
      if (bytes == null) {
        throw PlatformException(
          code: 'reader-capture',
          message: 'The reader could not be covered.',
        );
      }
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!host.mounted ||
          session != host.sessionId ||
          id != host.snapshot.bookId) {
        frame.image.dispose();
        return;
      }
      _modalImage = frame.image;
      setFrame(frame.image);
      await host.focusChrome();
      if (focused == true) _modalReturnFocus = (session, host.focusRevision);
      // The primary Flutter view must paint the exact captured pixels before
      // the native surface is covered. This is a frame acknowledgement, not a delay.
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!host.mounted) return;
    _modalFramePainted = true;
    await applyVisibility();
  }

  int _visibilityRevision = 0;
  bool get _surfaceVisible =>
      !(_modalOwners.isNotEmpty && _modalFramePainted) &&
      host.routeVisible &&
      _workspaceVisible &&
      _hasViewport &&
      !host.suspended &&
      host.snapshot.bookId != null &&
      host.snapshot.error == null;
  final _layoutVisibilityResults =
      <int, ({int revision, bool visible, Completer<void> result})>{};
  int _layoutVisibilityRequest = 0;
  String? _pausedPdfSession;

  void invalidateLayoutVisibility() {
    _visibilityRevision++;
    _pausedPdfSession = null;
    for (final pending in _layoutVisibilityResults.values) {
      if (!pending.result.isCompleted) pending.result.complete();
    }
    _layoutVisibilityResults.clear();
  }

  Future<void> _setPdfLayoutVisible(
    bool visible,
    int revision,
    bool Function() current,
  ) async {
    if (host.book?.format != 'pdf' ||
        !host.snapshot.ready ||
        host.snapshot.error != null) {
      return;
    }
    final session = host.sessionId;
    final request = ++_layoutVisibilityRequest, result = Completer<void>();
    _layoutVisibilityResults[request] = (
      revision: revision,
      visible: visible,
      result: result,
    );
    try {
      Future<void> deliver() async {
        await sendLayout({
          'visible': visible,
          'revision': revision,
          'request': request,
        }, current);
        if (!current() && !result.isCompleted) result.complete();
      }

      await Future.wait<void>([
        result.future.timeout(const Duration(seconds: 5)),
        deliver(),
      ], eagerError: true);
      if (current()) _pausedPdfSession = visible ? null : session;
    } catch (_) {
      if (current()) rethrow;
    } finally {
      _layoutVisibilityResults.remove(request);
    }
  }

  bool get canRenderAppearance =>
      host.snapshot.ready &&
      !host.suspended &&
      host.routeVisible &&
      (host.book?.format != 'pdf' ||
          (_surfaceVisible &&
              host.snapshot.surfaceVisible &&
              _pausedPdfSession != host.sessionId));

  Future<void> applyVisibility() async {
    final revision = ++_visibilityRevision, session = host.sessionId;
    final visible = _surfaceVisible;
    bool current() =>
        host.mounted &&
        revision == _visibilityRevision &&
        session == host.sessionId &&
        visible == _surfaceVisible;
    if (host.snapshot.bookId == null) return;
    if (!visible) {
      if (!host.routeVisible ||
          !_workspaceVisible ||
          host.suspended ||
          host.snapshot.error != null ||
          host.snapshot.modalFrame != null) {
        host.events.add({
          'type': 'annotationSurfaceHidden',
          'session': session,
          'modal':
              host.routeVisible &&
              !host.suspended &&
              host.snapshot.modalFrame != null,
        });
      }
      // PDF display tasks use the engine's normal animation-frame scheduler.
      // Drain while native frames are available, then prevent automatic layout
      // from restarting while the reader is hidden.
      await _setPdfLayoutVisible(false, revision, current);
      if (!current()) return;
    }
    await readerChannel.invokeMethod<void>('visible', visible);
    if (!current()) return;
    if (host.snapshot.surfaceVisible != visible) {
      setVisible(visible);
    }
    if (visible) {
      // The physical surface must produce frames before deferred PDF layout or
      // renderer-dependent appearance reconciliation can resume.
      await _setPdfLayoutVisible(true, revision, current);
      if (!current()) return;
      if (host.book?.format == 'pdf') await reconcile(current);
    }
    if (current() && interactive && host.snapshot.bookId != null) {
      await onInteractive(host.snapshot.bookId!, host.openingRevision);
    }
  }
}
