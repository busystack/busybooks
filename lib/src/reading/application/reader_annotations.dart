import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_commands.dart';
import '../../annotations/application/annotation_drafts.dart';
import '../../library/data/record_validation.dart'
    show validateAnnotationAnchor;
import '../../library/domain/book.dart';
import '../../workspace/workspace_controller.dart';
import '../domain/annotation_transfer.dart';
import '../domain/reading_navigation.dart';
import 'reader_session.dart';
import 'reader_state.dart';

/// Connects a single publication to the shared annotation commands. Rendering
/// and selection lifetimes belong here. The draft coordinator owns saves.
final class ReaderAnnotations {
  ReaderAnnotations(
    this.host,
    this.ref, {
    required this.canBeginRegion,
    required this.onBookmarkChanged,
  });
  final ReaderPresentationHost host;
  final Ref ref;
  final bool Function() canBeginRegion;
  final void Function() onBookmarkChanged;
  ReaderState get state => host.snapshot;
  int _annotationRevision = 0;
  int _regionRequest = 0;
  (String, int)? _regionSelection;
  Future<void> beginRegion() async {
    if (!canBeginRegion()) return;
    final session = host.sessionId;
    await host.dismissReaderControls();
    if (session != host.sessionId || !canBeginRegion()) return;
    final request = ++_regionRequest;
    _regionSelection = (session, request);
    await host.send('beginRegion', {'request': request});
  }

  AnnotationCommands get _annotations => ref.read(annotationCommandsProvider);
  String get highlightColor => _annotations.highlightColor;
  final _pendingBookmarks = <({String bookId, Map<String, dynamic> anchor})>[];
  bool pendingAt(String? bookId, Map<String, dynamic> location) =>
      _pendingBookmarks.any(
        (pending) =>
            pending.bookId == bookId &&
            sameBookmarkLocation(
              pending.anchor,
              (location['anchor'] as Map? ?? {}).cast<String, dynamic>(),
            ),
      );
  bool get canBookmark => !host.suspended && state.canBookmark;

  bool get bookmarked {
    final id = state.bookId, anchor = state.location['anchor'];
    return id != null &&
        anchor is Map &&
        _annotations.bookmarkAt(id, anchor.cast<String, dynamic>()) != null;
  }

  ReadingAnnotation? findAnnotation(ReadingAnnotation expected) {
    final current = ref
        .read(annotationDraftsProvider)
        .findAnnotation(
          expected.bookId,
          expected.id,
          ref.read(workspaceControllerProvider).annotations,
        );
    return current != null && sameReadingAnchor(current.anchor, expected.anchor)
        ? current
        : null;
  }

  void listen() {
    ref.listen(workspaceControllerProvider.select((s) => s.annotations), (
      before,
      after,
    ) {
      if (state.ready && !host.suspended) {
        unawaited(syncAnnotations().catchError((Object _) {}));
      }
    });
    ref.listen(annotationDraftsProvider, (before, after) {
      if (state.ready &&
          !host.suspended &&
          before != null &&
          annotations.any(
            (a) =>
                before.effectiveNote(a).trim().isNotEmpty !=
                after.effectiveNote(a).trim().isNotEmpty,
          )) {
        unawaited(syncAnnotations().catchError((Object _) {}));
      }
    });
  }

  List<ReadingAnnotation> get annotations => ref
      .read(workspaceControllerProvider)
      .annotations
      .where((x) => x.bookId == state.bookId)
      .toList();
  // The publication surface receives only fields needed to draw annotations.
  List<Map<String, dynamic>> get rendererAnnotations {
    final drafts = ref.read(annotationDraftsProvider);
    return [
      for (final a in annotations)
        {
          'id': a.id,
          'annotationKind': a.kind.name,
          'anchor': a.anchor,
          'color': a.color.name,
          'hasNote': drafts.effectiveNote(a).trim().isNotEmpty,
        },
    ];
  }

  Future<bool> acceptRegion(Map<String, dynamic> event) async {
    final book = host.book;
    if (!host.interactive ||
        book == null ||
        event['anchor'] is! Map ||
        _regionSelection != (host.sessionId, event['request'])) {
      return false;
    }
    final anchor = (event['anchor'] as Map).cast<String, dynamic>();
    validateAnnotationAnchor(anchor, book.format, 'region');
    if (anchor['region'] == null) return false;
    _regionSelection = null;
    await _annotations.highlight(
      book.id,
      anchor,
      reference: event['reference'] is String ? event['reference'] : '',
    );
    return true;
  }

  Future<void> toggleBookmark({
    Future<bool> Function()? confirmRemoval,
    String note = '',
  }) async {
    if (!canBookmark) return;
    final pending = (
      bookId: state.bookId!,
      anchor: Map<String, dynamic>.unmodifiable(
        (state.location['anchor'] as Map).cast<String, dynamic>(),
      ),
    );
    final reference = state.location['reference'] ?? '';
    _pendingBookmarks.add(pending);
    onBookmarkChanged();
    try {
      await _annotations.toggleBookmark(
        pending.bookId,
        pending.anchor,
        reference: reference,
        note: note,
        confirmRemoval: confirmRemoval,
      );
    } finally {
      _pendingBookmarks.remove(pending);
      if (ref.mounted) onBookmarkChanged();
    }
  }

  Future<void> highlight({
    String? color,
    String note = '',
    Map<String, dynamic>? passage,
  }) async {
    final selected = passage ?? state.selection;
    final id = state.bookId, anchor = selected?['anchor'];
    if (id == null || selected == null || anchor is! Map) return;
    await _annotations.highlight(
      id,
      anchor.cast<String, dynamic>(),
      text: selected['text'] ?? '',
      reference: selected['reference'] ?? state.location['reference'] ?? '',
      note: note,
      color: color,
    );
  }

  Future<bool> sendSnapshot(List<Map<String, dynamic>> values) async {
    final session = host.sessionId, revision = ++_annotationRevision;
    for (final batch in annotationTransfer(values, revision)) {
      if (session != host.sessionId || revision != _annotationRevision) {
        return false;
      }
      await host.send('annotations', batch);
    }
    return session == host.sessionId && revision == _annotationRevision;
  }

  Future<void> syncAnnotations() async {
    await sendSnapshot(rendererAnnotations);
  }
}
