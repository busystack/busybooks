import 'package:busybooks/src/book_workspace/application/book_presentation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('legacy book destinations keep a publication identity', () {
    for (final path in ['/read/book', '/notebook/book', '/split/book']) {
      expect(bookIdForRoute(path), 'book');
      expect(sameReaderBookRoutes('/read/book', path), isTrue);
      expect(sameReaderBookRoutes('/read/other', path), isFalse);
    }
    expect(readingRoute('book'), '/read/book');
    expect(bookIdForRoute('/read/book/extra'), isNull);
    expect(bookIdForRoute('/settings'), isNull);
    expect(sameReaderBookRoutes('/settings', '/workspace'), isFalse);
  });
}
