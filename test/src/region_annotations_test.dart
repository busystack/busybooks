import 'package:busybooks/src/library/data/record_validation.dart';
import 'package:busybooks/src/reading/domain/publication_capabilities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final pdf = <String, Object>{
    'kind': 'pdf-region',
    'version': 1,
    'format': 'pdf',
    'page': 2,
    'pageBox': [-50, -30, 550, 760],
    'region': [-10, 22, 100, 80],
  };
  final fixed = <String, Object>{
    'kind': 'fixed-region',
    'version': 1,
    'format': 'epub',
    'index': 0,
    'spineItem': 'cover',
    'cfi': 'epubcfi(/6/2[cover]!/4/2)',
    'intrinsicSize': [800, 1200],
    'region': [40, 180, 120, 160],
  };
  final illustration = <String, Object>{
    'kind': 'illustration-region',
    'version': 1,
    'format': 'epub',
    'index': 0,
    'spineItem': 'chapter',
    'cfi': 'epubcfi(/6/2[chapter]!/4/2)',
    'elementPath': [1, 0, 2],
    'elementKind': 'img',
    'region': [.2, .3, .4, .5],
  };
  final fb2 = {
    ...illustration,
    'format': 'fb2',
    'spineItem': 'body:0/part:0',
    'section': 'body:0/part:0',
  };

  test('typed region locators validate independently of reading positions', () {
    for (final anchor in [pdf, fixed, illustration, fb2]) {
      final format = anchor['format'] as String;
      expect(
        () => validateAnnotationAnchor(anchor, format, 'region'),
        returnsNormally,
      );
      expect(
        () => validateAnnotationAnchor(anchor, format, 'bookmark'),
        throwsFormatException,
      );
    }
  });

  test('region validation rejects mismatched formats and malformed bounds', () {
    expect(
      () => validateAnnotationAnchor(pdf, 'epub', 'region'),
      throwsFormatException,
    );
    for (final (anchor, change) in [
      (
        pdf,
        {
          'region': [-80, 10, 20, 20],
        },
      ),
      (
        pdf,
        {
          'region': [10, 10, 0, 10],
        },
      ),
      (
        pdf,
        {
          'region': [10, 10, double.nan, 10],
        },
      ),
      (
        pdf,
        {
          'rect': [0, 0, 10, 10],
        },
      ),
      (fixed, {'spineItem': ''}),
      (
        fixed,
        {
          'intrinsicSize': [150, 180],
        },
      ),
      (
        illustration,
        {
          'region': [.9, 0, .2, .2],
        },
      ),
      (
        illustration,
        {
          'elementPath': [3, -2],
        },
      ),
      (fb2, {'index': 1}),
      (fb2, {'section': 'temporary-output.xhtml'}),
    ]) {
      expect(
        () => validateAnnotationAnchor(
          {...anchor, ...change},
          anchor['format'] as String,
          'region',
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'region capabilities leave text selection and narration independent',
    () {
      for (final (format, fixed, page, illustration, text) in [
        ('pdf', false, true, false, true),
        ('epub', true, true, false, true),
        ('epub', false, false, true, true),
        ('fb2', false, false, true, true),
        ('cbz', true, true, false, false),
        ('cbr', true, true, false, false),
      ]) {
        final capabilities = PublicationCapabilities.forFormat(
          format,
          fixedLayout: fixed,
        );
        expect(capabilities.pageBasedLayout, page);
        expect(capabilities.pageRegions, page);
        expect(capabilities.illustrationRegions, illustration);
        expect(capabilities.textSelection, text);
        expect(capabilities.textSearch, text);
        expect(capabilities.narration, text);
      }
    },
  );
}
