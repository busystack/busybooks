import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../library/domain/book.dart';
import '../../library/domain/book_edit.dart';
import '../../reading/domain/reading_navigation.dart';
import '../../workspace/workspace_controller.dart';
import 'annotation_drafts.dart';

final annotationCommandsProvider = Provider(AnnotationCommands.new);

/// The caller captures the book and passage while it still owns the selection.
/// No write below depends on which book the reader is displaying when it ends.
final class AnnotationCommands {
  AnnotationCommands(this._ref);
  final Ref _ref;

  AnnotationDraftController get _drafts =>
      _ref.read(annotationDraftsProvider.notifier);
  WorkspaceController get _workspace =>
      _ref.read(workspaceControllerProvider.notifier);
  String get highlightColor =>
      _ref.read(appSettingsControllerProvider).data['highlightColor'] as String;

  ReadingAnnotation? bookmarkAt(String bookId, Map<String, dynamic> anchor) {
    final saved = _ref.read(workspaceControllerProvider).annotations;
    final notes = _ref.read(annotationDraftsProvider);
    bool matches(ReadingAnnotation a) =>
        a.bookId == bookId &&
        a.kind == AnnotationKind.bookmark &&
        sameBookmarkLocation(a.anchor, anchor);
    return saved.where(matches).firstOrNull ??
        notes.sources.values
            .where((a) => notes.drafts[a.id]?.creating == true && matches(a))
            .firstOrNull;
  }

  Future<void> toggleBookmark(
    String bookId,
    Map<String, dynamic> anchor, {
    required String reference,
    required String note,
    required Future<bool> Function()? confirmRemoval,
  }) {
    final existing = bookmarkAt(bookId, anchor);
    if (existing == null) {
      return _create(
        bookId,
        AnnotationKind.bookmark,
        anchor,
        reference: reference,
        note: note,
        color: AnnotationColor.values.byName(highlightColor),
      );
    }
    return _drafts.deleteAnnotation(
      existing.id,
      confirm: () async {
        if (existing.note.isEmpty &&
            !_ref
                .read(annotationDraftsProvider)
                .drafts
                .containsKey(existing.id)) {
          return true;
        }
        return await confirmRemoval?.call() ?? false;
      },
    );
  }

  Future<void> highlight(
    String bookId,
    Map<String, dynamic> anchor, {
    String reference = '',
    String text = '',
    String note = '',
    String? color,
    ReadingAnnotation? existing,
  }) async {
    final kind = anchor['region'] == null
        ? AnnotationKind.highlight
        : AnnotationKind.region;
    if (existing == null) {
      // The keyboard shortcut may retry the very selection whose insertion
      // failed. Keep the draft ID and any subsequent edits to its note.
      final notes = _ref.read(annotationDraftsProvider);
      final pending = notes.pendingAt(bookId, anchor);
      if (pending != null &&
          notes.drafts[pending.id]?.creating == true &&
          pending.kind == kind &&
          pending.text == text &&
          (note.isEmpty || note == pending.note)) {
        existing = pending;
      }
    }
    color ??= existing?.color.name ?? highlightColor;
    if (existing != null) {
      if (existing.bookId != bookId) {
        throw StateError('The selection belongs to another book.');
      }
      await changeColor(existing, color);
    } else {
      await _create(
        bookId,
        kind,
        anchor,
        text: text,
        reference: reference,
        note: note,
        color: AnnotationColor.values.byName(color),
      );
    }
    if (!_ref.mounted || highlightColor == color) return;
    try {
      await _ref.read(appSettingsControllerProvider.notifier).update({
        'highlightColor': color,
      });
    } catch (_) {
      // Settings.flush retries the preference. Retrying the already committed
      // highlight here would duplicate it.
    }
  }

  Future<void> changeColor(ReadingAnnotation annotation, String color) async {
    final selected = AnnotationColor.values.byName(color);
    // A failed creation has no row to patch yet. For saved annotations the
    // color patch is independent of any dirty note and its discard baseline.
    final draft = _ref.read(annotationDraftsProvider).drafts[annotation.id];
    if (draft != null && draft.creating) {
      await _drafts.save(annotation.id);
      if (annotation.color == selected) return;
    }
    await _workspace.updateAnnotation(
      annotation.id,
      ColorEdit(selected),
      bookId: annotation.bookId,
    );
  }

  Future<void> _create(
    String bookId,
    AnnotationKind kind,
    Map<String, dynamic> anchor, {
    required AnnotationColor color,
    required String reference,
    String text = '',
    String note = '',
  }) async {
    final time = DateTime.now().microsecondsSinceEpoch;
    final annotation = ReadingAnnotation.create(
      id: 'annotation-$time-${Random.secure().nextInt(1 << 32)}',
      kind: kind,
      bookId: bookId,
      anchor: anchor,
      text: text,
      reference: reference,
      note: note,
      color: color,
      created: time,
    );
    if (kind == AnnotationKind.bookmark && note.isEmpty) {
      await _workspace.saveAnnotation(annotation);
      return;
    }
    _drafts.create(annotation, note);
    await _drafts.save(annotation.id);
  }
}
