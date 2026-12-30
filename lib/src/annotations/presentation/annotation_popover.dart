import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization.dart';
import '../../app/ipad_menu.dart';
import '../../app/design/material.dart';
import '../../app/busybooks_glyphs.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_design.dart';
import '../../app/product_actions.dart' show confirm, runAppAction;
import '../../library/domain/annotation_limits.dart';
import '../../library/domain/book.dart';
import '../../reading/application/reader_controller.dart';
import '../../workspace/workspace_controller.dart';
import '../application/annotation_commands.dart';
import '../application/annotation_drafts.dart';
import 'annotation_actions.dart';
import 'annotation_presentation.dart';
import 'annotation_swatch.dart';

part 'ipad_note.dart';

const annotationPopoverChannel = MethodChannel('busybooks/annotation_popover');

/// Note contents and editing commands use the application channel. The
/// publication renderer supplies the anchor geometry through its own channel.
final class AnnotationPopoverPresentation {
  AnnotationPopoverPresentation(this.ref, this.reader, this.context);

  final WidgetRef ref;
  final ReaderController reader;
  final BuildContext context;
  static int _nextId = 0;
  int? _id;
  int? _activation;
  String? _session, _bookId, _annotationId;
  bool _editing = false;
  bool _inputRejected = false;
  bool _unavailable = false;
  Rect? _readerAnchor;
  int _inputRevision = 0;
  int? _confirmingDiscard;

  void surfaceHidden({required bool modal}) {
    if (modal && _confirmingDiscard == _id) return;
    unawaited(dismiss());
  }

  void attach() {
    if (!isIPad) annotationPopoverChannel.setMethodCallHandler(_event);
  }

  RawDialogRoute<void>? _route;
  GlobalKey<_NoteState>? _editor;

  void dispose() {
    if (!isIPad) annotationPopoverChannel.setMethodCallHandler(null);
    unawaited(dismiss());
  }

  ReadingAnnotation? get _annotation {
    final bookId = _bookId, annotationId = _annotationId;
    if (!context.mounted ||
        bookId == null ||
        annotationId == null ||
        bookId != reader.stateBookId ||
        _session != reader.sessionId) {
      return null;
    }
    return ref
        .read(annotationDraftsProvider)
        .findAnnotation(
          bookId,
          annotationId,
          ref.read(workspaceControllerProvider).annotations,
        );
  }

  Future<bool> show(
    ReadingAnnotation annotation,
    Rect anchor,
    int? activation, {
    Rect? readerBounds,
    bool editing = false,
  }) async {
    final session = reader.sessionId;
    final viewport = readerBounds ?? reader.viewport;
    if (!anchor.isFinite ||
        anchor.isEmpty ||
        !anchor.overlaps(viewport) ||
        annotation.bookId != reader.stateBookId ||
        activation != null &&
            !reader.ownsAnnotationActivation(session, activation)) {
      return false;
    }
    if (isIPad && _id != null) {
      await dismiss();
      if (!context.mounted || reader.sessionId != session || _id != null) {
        return false;
      }
    }
    final id = ++_nextId;
    _id = id;
    _activation = activation;
    _session = session;
    _bookId = annotation.bookId;
    _annotationId = annotation.id;
    _editing = editing;
    _inputRejected = false;
    _inputRevision = 0;
    _unavailable = activation == null;
    _readerAnchor = activation == null ? null : anchor.shift(-viewport.topLeft);
    final labels = context.l10n;
    final surface = BusyBooksSurfaceColors.of(context);
    final drafts = ref.read(annotationDraftsProvider);
    final book = ref
        .read(workspaceControllerProvider)
        .bookById(annotation.bookId);
    final contextTitle =
        '${annotationTypeLabel(context, annotation.kind)} · ${annotationReference(context, annotation, book: book)}';
    final shown = isIPad
        ? _present(id, anchor, contextTitle)
        : await _invoke<bool>('show', {
            'id': id,
            'anchor': _rectangle(anchor.intersect(viewport)),
            'viewport': _rectangle(viewport),
            'title': _unavailable
                ? '${labels.annotationLocationUnavailable} · $contextTitle'
                : contextTitle,
            'unavailable': _unavailable,
            'background': surface.popover.toARGB32(),
            'border': surface.floatingBorder.toARGB32(),
            'foreground': surface.foreground.toARGB32(),
            'note': drafts.effectiveNote(annotation),
            'hasNote': drafts.effectiveNote(annotation).trim().isNotEmpty,
            'editing': editing,
            'message': drafts.drafts[annotation.id]?.error == null
                ? ''
                : labels.noteSaveFailed,
            'noteLabel': labels.note,
            'add': labels.addNote,
            'edit': labels.editNote,
            'deleteNote': labels.deleteNote,
            'deleteAnnotation': labels.deleteAnnotation,
            'close': labels.close,
            'retry': labels.retry,
            'discard': labels.discard,
            'yellow': labels.yellow,
            'green': labels.green,
            'blue': labels.blue,
            'pink': labels.pink,
          });
    if (_id != id) return false;
    if (shown != true ||
        _annotation == null ||
        activation != null &&
            !reader.ownsAnnotationActivation(session, activation)) {
      await dismiss();
      return false;
    }
    if (activation != null) {
      await reader.send('watchAnnotation', {'activation': activation});
    }
    return _id == id;
  }

  Future<void> dismiss({bool restoreFocus = false}) async {
    final id = _id;
    final activation = _activation, session = _session;
    _id = null;
    _activation = null;
    _bookId = null;
    _annotationId = null;
    _session = null;
    _editing = false;
    _inputRejected = false;
    _unavailable = false;
    _readerAnchor = null;
    if (isIPad) {
      final route = _route;
      _route = null;
      _editor = null;
      if (route != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
        WidgetsBinding.instance.scheduleFrame();
      }
    } else if (id != null) {
      await _invoke<void>('dismiss', {'id': id, 'restoreFocus': restoreFocus});
    }
    if (activation != null && session == reader.sessionId) {
      await reader.send('unwatchAnnotation', {'activation': activation});
    }
  }

  Future<void> move(Map<String, dynamic> event) async {
    final id = _id;
    if (id == null ||
        event['session'] != _session ||
        event['activation'] != _activation ||
        event['annotationId'] != _annotationId) {
      return;
    }
    final rect = event['rect'], viewport = reader.viewport;
    if (rect is! Rect || !rect.isFinite || !rect.overlaps(viewport)) {
      await dismiss(restoreFocus: true);
      return;
    }
    _readerAnchor = rect.shift(-viewport.topLeft);
    await updateViewport();
  }

  Future<void> updateViewport() async {
    final id = _id, local = _readerAnchor;
    if (id == null || local == null) return;
    final viewport = reader.viewport, rect = local.shift(viewport.topLeft);
    if (!rect.overlaps(viewport)) {
      await dismiss(restoreFocus: true);
      return;
    }
    if (isIPad) {
      _editor?.currentState?.move(rect.intersect(viewport));
      return;
    }
    await _invoke<void>('anchor', {
      'id': id,
      'anchor': _rectangle(rect.intersect(viewport)),
      'viewport': _rectangle(viewport),
    });
  }

  Future<void> refresh() async {
    final id = _id;
    if (id == null) return;
    final annotation = _annotation;
    if (annotation == null) {
      await dismiss();
      return;
    }
    final drafts = ref.read(annotationDraftsProvider);
    if (isIPad) return;
    final draft = drafts.drafts[annotation.id];
    await _invoke<void>('status', {
      'id': id,
      'message': _inputRejected
          ? context.l10n.noteInputLimit
          : draft?.error == null
          ? ''
          : context.l10n.noteSaveFailed,
      if (!_editing) 'note': drafts.effectiveNote(annotation),
      'hasNote': drafts.effectiveNote(annotation).trim().isNotEmpty,
    });
  }

  Future<void> _event(MethodCall call) async {
    final event = call.arguments;
    if (call.method != 'event' || event is! Map || event['id'] != _id) return;
    final annotation = _annotation;
    if (annotation == null) {
      await dismiss();
      return;
    }
    final notes = ref.read(annotationDraftsProvider.notifier);
    switch (event['action']) {
      case 'dismiss':
        await dismiss();
      case 'edit':
        _editing = true;
      case 'read':
        _editing = false;
        _inputRejected = false;
        await refresh();
      case 'change':
        final value = event['value'];
        if (!_editing || value is! String) return;
        if (event['inputRevision'] case final int inputRevision) {
          _inputRevision = inputRevision;
        }
        _inputRejected = !validAnnotationText(value);
        if (!_inputRejected) notes.edit(annotation, value);
        await refresh();
      case 'deleteNote':
        if (isIPad) {
          final id = _id;
          _confirmingDiscard = id;
          try {
            final l = context.l10n;
            if (!await confirm(
                  context,
                  l.deleteNote,
                  l.deleteNoteHelp,
                  destructive: true,
                  acceptLabel: l.deleteNote,
                ) ||
                _id != id ||
                _annotation == null) {
              return;
            }
          } finally {
            if (_confirmingDiscard == id) _confirmingDiscard = null;
          }
        }
        _editing = false;
        notes.edit(annotation, '');
      case 'deleteAnnotation':
        await dismiss();
        if (context.mounted) await deleteAnnotation(context, ref, annotation);
      case 'retry':
        try {
          await notes.save(annotation.id);
        } catch (_) {
          // The draft retains its error and stays available to retry.
        }
        await refresh();
      case 'discard':
        await _discard(annotation, notes);
      case final String action when action.startsWith('color:'):
        final color = action.substring('color:'.length);
        if (!AnnotationColor.supports(color)) return;
        await ref
            .read(annotationCommandsProvider)
            .changeColor(annotation, color);
    }
  }

  Future<void> _discard(
    ReadingAnnotation annotation,
    AnnotationDraftController notes,
  ) async {
    final id = _id!;
    if (_confirmingDiscard == id) return;
    _confirmingDiscard = id;
    try {
      final restored = await notes.discard(
        annotation.id,
        confirm: () async {
          if (!isIPad) await _invoke<void>('suspend', {'id': id});
          if (!context.mounted || _id != id) return false;
          return confirm(
            context,
            context.l10n.discard,
            context.l10n.discardNoteHelp,
            destructive: true,
            acceptLabel: context.l10n.discard,
          );
        },
      );
      if (!restored || _id != id) return;
      final current = _annotation;
      if (current == null) {
        await dismiss();
        return;
      }
      final drafts = ref.read(annotationDraftsProvider);
      final text = drafts.effectiveNote(current);
      final keepEditing = _editing && drafts.drafts[current.id] != null;
      final revision = _inputRevision;
      final synchronized = isIPad
          ? _editor?.currentState?.restore(revision, text, keepEditing)
          : await _invoke<bool>('restoreEditor', {
              'id': id,
              'inputRevision': revision,
              'note': text,
              'hasNote': text.trim().isNotEmpty,
              'editing': keepEditing,
            });
      if (_id != id) return;
      if (synchronized == true && revision == _inputRevision) {
        _editing = keepEditing;
        _inputRejected = false;
      }
      await refresh();
    } catch (_) {
      if (_id == id) await refresh();
    } finally {
      if (_confirmingDiscard == id) _confirmingDiscard = null;
      if (!isIPad && _id == id) await _invoke<void>('resume', {'id': id});
    }
  }

  bool _present(int id, Rect anchor, String title) {
    final navigator = Navigator.of(context);
    final key = _editor = GlobalKey<_NoteState>();
    final route = _route = RawDialogRoute<void>(
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black12,
      transitionDuration: Duration.zero,
      pageBuilder: (_, _, _) =>
          _Note(key: key, owner: this, id: id, anchor: anchor, title: title),
    );
    unawaited(
      navigator.push(route).then((_) {
        if (_id == id) unawaited(dismiss());
      }),
    );
    return true;
  }

  static List<double> _rectangle(Rect rect) => [
    rect.left,
    rect.top,
    rect.width,
    rect.height,
  ];

  static Future<T?> _invoke<T>(String method, Map<String, Object> data) async {
    try {
      return await annotationPopoverChannel.invokeMethod<T>(method, data);
    } on MissingPluginException {
      return null;
    }
  }
}
