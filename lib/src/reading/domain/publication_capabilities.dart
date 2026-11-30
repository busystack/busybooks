import '../../library/domain/book_format.dart';

/// Format capabilities are independent of the current renderer focus and view.
final class PublicationCapabilities {
  PublicationCapabilities.forFormat(String? format, {required bool fixedLayout})
    : comicPresentation = isComicFormat(format ?? ''),
      pageBasedLayout =
          isPageFormat(format ?? '') || format == 'epub' && fixedLayout,
      textSelection = _textFormats.contains(format),
      textSearch = _textFormats.contains(format),
      narration = _textFormats.contains(format),
      pageRegions =
          isPageFormat(format ?? '') || format == 'epub' && fixedLayout,
      illustrationRegions = format == 'fb2' || format == 'epub' && !fixedLayout;

  static const _textFormats = {'pdf', 'epub', 'fb2'};

  final bool comicPresentation;
  final bool pageBasedLayout;
  final bool textSelection;
  final bool textSearch;
  final bool narration;
  final bool pageRegions;
  final bool illustrationRegions;
}
