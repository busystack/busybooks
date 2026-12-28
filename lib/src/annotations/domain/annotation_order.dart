import '../../library/domain/book.dart';

enum AnnotationSort { bookOrder, recentlyAdded, type }

int compareAnnotations(
  ReadingAnnotation a,
  ReadingAnnotation b,
  AnnotationSort sort,
) {
  int recent() => (b.created ?? 0).compareTo(a.created ?? 0);
  final primary = switch (sort) {
    AnnotationSort.bookOrder => _compareLocations(
      a.anchor,
      b.anchor,
      a.created ?? 0,
      b.created ?? 0,
    ),
    AnnotationSort.recentlyAdded => recent(),
    AnnotationSort.type => a.kind.name.compareTo(b.kind.name),
  };
  if (primary != 0) return primary;
  if (sort == AnnotationSort.type) {
    final timestamp = recent();
    if (timestamp != 0) return timestamp;
  }
  return a.id.compareTo(b.id);
}

// The same ordering is used by the sidebar and portable annotation export.
int compareAnnotationLocations(Map first, Map second) => _compareLocations(
  first['anchor'] as Map,
  second['anchor'] as Map,
  first['created'] as num? ?? 0,
  second['created'] as num? ?? 0,
);

int _compareLocations(Map a, Map b, num firstCreated, num secondCreated) {
  final page = ((a['page'] ?? a['index'] ?? 0) as num).compareTo(
    (b['page'] ?? b['index'] ?? 0) as num,
  );
  if (page != 0) return page;
  if (a['kind'] == 'comic' || b['kind'] == 'comic') {
    if (a['kind'] != b['kind']) return a['kind'] == 'comic' ? 1 : -1;
    final ra = a['region'] as List?, rb = b['region'] as List?;
    if (ra == null && rb != null) return -1;
    if (ra != null && rb == null) return 1;
    if (ra != null && rb != null) {
      final vertical = (ra[1] as num).compareTo(rb[1] as num);
      if (vertical != 0) return vertical;
      final horizontal = (ra[0] as num).compareTo(rb[0] as num);
      if (horizontal != 0) return horizontal;
    }
    // Image locations never have PDF coordinates, even in older malformed data.
    return firstCreated.compareTo(secondCreated);
  }
  if (a['page'] != null && b['page'] != null) {
    final left = (a['segments'] as List?)?.firstOrNull as Map?;
    final right = (b['segments'] as List?)?.firstOrNull as Map?;
    if (left != null && right != null) {
      final offset = ((left['start'] ?? 0) as num).compareTo(
        (right['start'] ?? 0) as num,
      );
      if (offset != 0) return offset;
    } else {
      num top(Map anchor, Map? segment) {
        final region = anchor['region'] as List?;
        if (anchor['kind'] == 'pdf-region' && region != null) {
          return (region[1] as num) + (region[3] as num);
        }
        final boxes = segment?['boxes'] as List?;
        if (boxes?.isNotEmpty == true) return (boxes!.first as List)[1] as num;
        return (anchor['point'] as List?)?[1] as num? ?? double.infinity;
      }

      final position = top(b, right).compareTo(top(a, left));
      if (position != 0) return position;
    }
  }
  for (final end in [false, true]) {
    final left = _cfiSteps(a['cfi'] as String? ?? '', end),
        right = _cfiSteps(b['cfi'] as String? ?? '', end);
    for (var index = 0; index < left.length && index < right.length; index++) {
      final order = left[index].compareTo(right[index]);
      if (order != 0) return order;
    }
    final length = left.length.compareTo(right.length);
    if (length != 0) return length;
  }
  if (a['kind'] == b['kind'] && a['region'] is List && b['region'] is List) {
    final left = a['region'] as List, right = b['region'] as List;
    final vertical = (left[1] as num).compareTo(right[1] as num);
    if (vertical != 0) return a['kind'] == 'pdf-region' ? -vertical : vertical;
    final horizontal = (left[0] as num).compareTo(right[0] as num);
    if (horizontal != 0) return horizontal;
  }
  return firstCreated.compareTo(secondCreated);
}

List<num> _cfiSteps(String cfi, bool end) {
  final path = StringBuffer();
  var assertion = false, escaped = false;
  for (final rune in cfi.runes) {
    final char = String.fromCharCode(rune);
    if (escaped) {
      escaped = false;
    } else if (char == '^') {
      escaped = true;
    } else if (char == '[') {
      assertion = true;
    } else if (char == ']') {
      assertion = false;
    } else if (!assertion) {
      path.write(char);
    }
  }
  final range = path.toString().split(',');
  // Relative endpoints extend the common parent, including an empty endpoint.
  // Comparing their concatenated digits would instead mix start/end positions.
  final point = range.first + (range.length == 3 ? range[end ? 2 : 1] : '');
  return RegExp(r'\d+(?:\.\d+)?')
      .allMatches(point)
      .map((m) => num.parse(m[0]!))
      .toList();
}
