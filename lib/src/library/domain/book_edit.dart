import 'annotation_limits.dart';
import 'immutable_json.dart';

/// Each writer owns a distinct set of fields. A cleared cover or appearance
/// is an explicit edit, independent of publication discovery and progress.
sealed class BookEdit {
  const BookEdit();
}

final class BookProperties extends BookEdit {
  const BookProperties({
    required this.title,
    required this.author,
    required this.series,
    required this.seriesOrder,
    required this.cover,
    required this.coverEdited,
  });
  final String title, author, series;
  final num seriesOrder;
  final String? cover;
  final bool coverEdited;
}

final class BookAppearance extends BookEdit {
  BookAppearance(Map<String, dynamic>? appearance)
    : value = appearance == null ? null : immutableJson(appearance);
  final Map<String, dynamic>? value;
}

final class PublicationMetadata extends BookEdit {
  PublicationMetadata({
    this.pdfValidated = false,
    this.title,
    this.author,
    this.language,
    this.cover,
    this.pages,
    List<String>? labels,
    List<Map<String, dynamic>>? outline,
  }) : pageLabels = labels == null ? null : List<String>.unmodifiable(labels),
       outline = outline == null ? null : immutableRecords(outline);
  final bool pdfValidated;
  final String? title, author, language, cover;
  final int? pages;
  final List<String>? pageLabels;
  final List<Map<String, dynamic>>? outline;
}

sealed class AnnotationEdit {
  const AnnotationEdit();
}

final class NoteEdit extends AnnotationEdit {
  const NoteEdit(this.text);
  final String text;
}

final class ColorEdit extends AnnotationEdit {
  const ColorEdit(this.color);
  final AnnotationColor color;
}
