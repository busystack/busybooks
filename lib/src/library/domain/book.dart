import '../../core/reading_preferences.dart';
import 'annotation_limits.dart';
import 'book_format.dart';
import 'immutable_json.dart';

export 'annotation_limits.dart' show AnnotationKind, AnnotationColor;

enum BookAvailability { unverified, available, missing, denied, changed }

enum ReadingStatus { unread, reading, finished }

/// A path and its verification belong to one opening, never to a metadata edit.
final class BookSource {
  const BookSource(
    this.path, {
    this.status = BookAvailability.unverified,
    this.validationToken,
    this.error,
  });

  factory BookSource.fromJson(Map value) => BookSource(
    value['path'] as String? ?? '',
    status: BookAvailability.values.byName(
      value['status'] as String? ?? 'unverified',
    ),
    validationToken: value['validationToken'] as String?,
    error: value['fileError'] as String?,
  );

  final String path;
  final BookAvailability status;
  final String? validationToken, error;
}

/// One renderer location, captured before it enters the autosave queue.
final class ReadingPosition {
  ReadingPosition({required Map anchor, required this.progress, this.reference})
    : anchor = immutableJson(anchor);
  final Map<String, dynamic> anchor;
  final double progress;
  final String? reference;
}

/// The compact result of a reading update. Large publication data stays shared.
final class ReadingProgress {
  ReadingProgress.fromJson(Map value)
    : status = ReadingStatus.values.byName(
        value['state'] as String? ?? 'unread',
      ),
      progress = (value['progress'] as num? ?? 0).toDouble(),
      read = value['read'] as int? ?? 0,
      reference = value['reference'] as String?,
      anchor = value['anchor'] == null
          ? null
          : immutableJson(value['anchor'] as Map);

  final ReadingStatus status;
  final double progress;
  final int read;
  final String? reference;
  final Map<String, dynamic>? anchor;
}

/// The persisted publication fields are independent of both file selection
/// and the collection in which the book is displayed.
final class BookDetails {
  BookDetails.fromJson(Map value)
    : id = value['id'] as String,
      format = value['format'] as String,
      title = value['title'] as String? ?? '',
      author = value['author'] as String? ?? '',
      series = value['series'] as String? ?? '',
      seriesOrder = value['seriesOrder'] as num? ?? 0,
      language = value['language'] as String? ?? '',
      added = value['added'] as int? ?? 0,
      cover = value['cover'] as String?,
      metadataEdited = value['metadataEdited'] == true,
      engineValidated = value['engineValidated'] == true,
      direction = value['direction'] as String?,
      coverEdited = (value['coverEdited'] ?? value['metadataEdited']) == true,
      originalSuffix = value['originalSuffix'] as String?,
      referencePath = value['referencePath'] as String?,
      paths = List<String>.unmodifiable(value['paths'] as List? ?? const []),
      appearance = value['appearance'] == null
          ? null
          : immutableJson(
              ReadingProfile.forFormat(value['format'] as String?)
                  .normalize(value['appearance']),
            ),
      pages = value['pages'] as int? ?? 0,
      pageLabels = List<String>.unmodifiable(
        value['pageLabels'] as List? ?? const [],
      ),
      outline = value['outline'] == null
          ? null
          : immutableRecords(value['outline'] as List);

  // Catalog rows keep the same fields as the worker's collection query.
  // Share immutable values without retaining the publication's navigation data.
  BookDetails._catalog(BookDetails book)
    : id = book.id,
      format = book.format,
      title = book.title,
      author = book.author,
      series = book.series,
      seriesOrder = book.seriesOrder,
      language = book.language,
      added = book.added,
      cover = book.cover,
      metadataEdited = book.metadataEdited,
      engineValidated = book.engineValidated,
      direction = book.direction,
      coverEdited = book.coverEdited,
      originalSuffix = book.originalSuffix,
      referencePath = book.referencePath,
      paths = book.paths,
      appearance = book.appearance,
      pages = book.pages,
      pageLabels = const [],
      outline = null;

  final String id, format, title, author, series, language;
  final String? cover, originalSuffix, referencePath, direction;
  final bool metadataEdited, coverEdited, engineValidated;
  final num seriesOrder;
  final int added, pages;
  final List<String> paths, pageLabels;
  final List<Map<String, dynamic>>? outline;
  final Map<String, dynamic>? appearance;
}

final class Book {
  Book(Map value)
    : this._(
        BookDetails.fromJson(value),
        ReadingProgress.fromJson(value),
        BookSource.fromJson(value),
        value['membershipOrder'] as int?,
      );

  const Book._(this.details, this.reading, this.source, this.membershipOrder);
  final BookDetails details;
  final ReadingProgress reading;
  final BookSource source;
  final int? membershipOrder;

  String get id => details.id;
  String get path => source.path;
  String get referencePath => details.referencePath ?? path;
  bool get available => source.status == BookAvailability.available;
  String get title => details.title;
  String get author => details.author;
  String get series => details.series;
  num get seriesOrder => details.seriesOrder;
  String get language => details.language;
  String get format => details.format;
  bool get comic => isComicFormat(format);
  bool get pageBased => isPageFormat(format);
  bool get textInteraction => !comic;
  String get originalSuffix =>
      originalBookSuffix(path) ?? details.originalSuffix ?? format;
  String? get cover => details.cover;
  int get added => details.added;
  Map<String, dynamic>? get appearance => details.appearance;
  double get progress => reading.progress;
  int get read => reading.read;
  Map<String, dynamic>? get anchor => reading.anchor;

  Book withReading(ReadingProgress value) =>
      Book._(details, value, source, membershipOrder);
  Book withSource(BookSource value) =>
      Book._(details, reading, value, membershipOrder);
  Book asCatalogEntry() => details.outline == null && details.pageLabels.isEmpty
      ? this
      : Book._(BookDetails._catalog(details), reading, source, membershipOrder);
  Book inMembership(int? order) =>
      order == membershipOrder ? this : Book._(details, reading, source, order);
}

final class ReadingAnnotation {
  ReadingAnnotation(Map value)
    : this.create(
        id: value['id'] as String,
        bookId: value['bookId'] as String,
        kind: AnnotationKind.values.byName(
          value['annotationKind'] as String? ?? 'bookmark',
        ),
        anchor: value['anchor'] as Map,
        text: value['text'] as String? ?? '',
        note: value['note'] as String? ?? '',
        color: AnnotationColor.values.byName(
          value['color'] as String? ?? 'yellow',
        ),
        reference: value['reference'] as String? ?? '',
        created: value['created'] as int?,
      );

  ReadingAnnotation.create({
    required this.id,
    required this.bookId,
    required this.kind,
    required Map anchor,
    required this.created,
    this.text = '',
    this.note = '',
    this.color = AnnotationColor.yellow,
    this.reference = '',
  }) : anchor = immutableJson(anchor);

  final String id, bookId, text, note, reference;
  final AnnotationKind kind;
  final AnnotationColor color;
  final int? created;
  final Map<String, dynamic> anchor;

  ReadingAnnotation.withNote(ReadingAnnotation original, this.note)
    : id = original.id,
      bookId = original.bookId,
      kind = original.kind,
      anchor = original.anchor,
      text = original.text,
      color = original.color,
      reference = original.reference,
      created = original.created;

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': 'annotation',
    'bookId': bookId,
    'annotationKind': kind.name,
    'anchor': anchor,
    'text': text,
    'reference': reference,
    'note': note,
    'color': color.name,
    if (created != null) 'created': created,
  };
}
