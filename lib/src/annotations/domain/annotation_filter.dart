import '../../library/domain/book.dart';

enum AnnotationTypeFilter {
  all(null),
  highlights(AnnotationKind.highlight),
  bookmarks(AnnotationKind.bookmark),
  regions(AnnotationKind.region);

  const AnnotationTypeFilter(this.kind);
  final AnnotationKind? kind;
  bool includes(ReadingAnnotation annotation) =>
      kind == null || annotation.kind == kind;
}
