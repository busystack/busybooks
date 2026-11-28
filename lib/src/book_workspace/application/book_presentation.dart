String readingRoute(String bookId) => '/read/$bookId';

String? bookIdForRoute(String path) =>
    RegExp(r'^/(?:read|notebook|split)/([^/]+)$').firstMatch(path)?.group(1);

bool sameReaderBookRoutes(String first, String second) {
  final id = bookIdForRoute(first);
  return id != null && id == bookIdForRoute(second);
}
