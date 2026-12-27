bool sameBookmarkLocation(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (a['page'] is int && b['page'] is int) return a['page'] == b['page'];
  return a['cfi'] is String && a['cfi'] == b['cfi'];
}

/// Match the full range or region regardless of map insertion order.
bool sameReadingAnchor(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && sameReadingAnchor(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameReadingAnchor(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
