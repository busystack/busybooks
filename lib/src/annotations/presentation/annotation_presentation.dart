import 'package:flutter/widgets.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../app/localization.dart';
import '../../library/domain/book.dart';
import '../../reading/domain/publication_outline.dart';
import '../../reading/presentation/publication_location.dart';
import '../domain/annotation_filter.dart';

String annotationColorLabel(AppLocalizations l, AnnotationColor color) =>
    switch (color) {
      AnnotationColor.green => l.green,
      AnnotationColor.blue => l.blue,
      AnnotationColor.pink => l.pink,
      AnnotationColor.yellow => l.yellow,
    };

// Existing Reading highlight swatches, shared by its editors and saved rows.
Color annotationHighlightColor(AnnotationColor color) => Color(switch (color) {
  AnnotationColor.green => 0xff70c77d,
  AnnotationColor.blue => 0xff6ab7ed,
  AnnotationColor.pink => 0xffe997ba,
  AnnotationColor.yellow => 0xfff5d547,
});
String annotationPreview(String text) {
  var end = text.length > 512 ? 512 : text.length;
  if (end > 0 &&
      end < text.length &&
      text.codeUnitAt(end - 1) >= 0xd800 &&
      text.codeUnitAt(end - 1) <= 0xdbff) {
    end--;
  }
  return '${text.substring(0, end).replaceAll(RegExp(r'\s+'), ' ').trim()}${end < text.length ? '…' : ''}';
}

String annotationReference(
  BuildContext context,
  ReadingAnnotation a, {
  Book? book,
}) {
  final page = a.anchor['page'];
  if (page is int && book?.format == 'pdf') {
    return describePublicationPage(
      context.l10n,
      PublicationPageReference.pdf(
        page,
        book!.details.pages,
        book.details.pageLabels,
      ),
    );
  }
  if (a.reference.isNotEmpty &&
      !a.reference.contains('epubcfi(') &&
      !a.reference.startsWith('{')) {
    return a.reference;
  }
  if (page is int) return '${context.l10n.page} ${page + 1}';
  final index = a.anchor['index'];
  return index is int
      ? '${context.l10n.section} ${index + 1}'
      : context.l10n.savedLocation;
}

String annotationTypeLabel(BuildContext context, AnnotationKind kind) =>
    switch (kind) {
      AnnotationKind.highlight => context.l10n.highlight,
      AnnotationKind.region => context.l10n.region,
      AnnotationKind.bookmark => context.l10n.bookmark,
    };

String annotationFilterLabel(
  BuildContext context,
  AnnotationTypeFilter filter,
) => switch (filter) {
  AnnotationTypeFilter.highlights => context.l10n.highlights,
  AnnotationTypeFilter.bookmarks => context.l10n.bookmarks,
  AnnotationTypeFilter.regions => context.l10n.regions,
  AnnotationTypeFilter.all => context.l10n.allTypes,
};

DateTime? annotationCreationTime(ReadingAnnotation annotation) {
  final timestamp = annotation.created;
  return timestamp is int && timestamp >= 0 && timestamp <= 8640000000000000000
      ? DateTime.fromMicrosecondsSinceEpoch(timestamp)
      : null;
}
