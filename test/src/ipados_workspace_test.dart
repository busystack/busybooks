import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('temporary navigation cannot overwrite permanent visibility or outline state', () {
    const wide = BookSidebarState(
      open: true,
      expanded: {'volume'},
      scroll: {'outline': 72},
    );
    final narrow = wide.copy(temporaryOpen: true).copy(temporaryOpen: false);
    expect(narrow.visible(true), isFalse);
    expect(narrow.visible(false), isTrue);
    expect(narrow.expanded, {'volume'});
    expect(narrow.scroll['outline'], 72);
    final overlay = const BookSidebarState().copy(temporaryOpen: true);
    expect(overlay.visible(false), isFalse);
    expect(overlay.visible(true), isTrue);
  });
}
