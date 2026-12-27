import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/publication_metadata.dart';
import 'package:busybooks/src/reading/application/reader_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  var state = const ReaderState();
  var writes = 0, publications = 0;
  final stored = <String, dynamic>{};
  late PublicationMetadataHandler handler;
  setUp(() {
    state = const ReaderState();
    writes = publications = 0;
    stored
      ..clear()
      ..addAll({'id': 'pdf', 'format': 'pdf'});
    handler = PublicationMetadataHandler(
      coverFromData: (_) async => null,
      persist: (_, edit) async {
        writes++;
        if (edit.pdfValidated) stored['engineValidated'] = true;
        if (edit.outline != null) stored['outline'] = edit.outline;
        if (edit.pages != null) stored['pages'] = edit.pages;
        if (edit.pageLabels != null) stored['pageLabels'] = edit.pageLabels;
      },
    );
  });

  Future<void> metadata(Map<String, dynamic> event) async {
    await handler.receive(
      event,
      book: Book(stored),
      read: () => state,
      isCurrent: () => true,
      publish: (next) {
        state = next;
        publications++;
      },
    );
  }

  const chapter = {'id': 'n', 'label': 'Chapter', 'depth': 0, 'href': ''};
  test('outline assembly snapshots records when each chunk arrives', () async {
    final chunk = {...chapter};
    await metadata({
      'tocOffset': 0,
      'tocComplete': false,
      'outlineRevision': 1,
      'toc': [chunk],
    });
    chunk['label'] = 'Changed after delivery';
    await metadata({
      'tocOffset': 1,
      'tocComplete': true,
      'outlineRevision': 1,
      'toc': [],
    });
    expect(state.toc.single, chapter);
  });

  final resolved = {
    ...chapter,
    'href': '2',
    'anchor': {'page': 2},
  };
  Map<String, dynamic> structure(int revision) => {
    'outlineRevision': revision,
    'tocOffset': 0,
    'tocComplete': true,
    'toc': [chapter],
  };

  test(
    'PDF structure stays visible without overwriting a saved destination',
    () async {
      stored['outline'] = [resolved];
      stored['pageLabels'] = ['i', 'ii'];
      await metadata({
        ...structure(1),
        'pages': 9,
        'labels': ['1', '2'],
        'labelsPending': true,
      });
      expect(state.labels, ['1', '2']);
      expect(stored['pageLabels'], ['i', 'ii']);
      expect(state.toc.single, chapter);
      expect(stored['pages'], 9);
      expect(stored['outline'], [resolved]);
      await metadata({
        'outlineRevision': 1,
        'tocUpdates': [
          {
            'id': 'n',
            'anchor': {'page': 4},
          },
        ],
      });
      expect(state.toc.single['anchor'], {'page': 4});
      handler.reset();
      expect(stored['outline'], [resolved]);
    },
  );

  test(
    'failed PDF resolution cannot commit a partial or late result',
    () async {
      stored['outline'] = [resolved];
      await metadata(structure(1));
      await metadata({'outlineFailed': true});
      await metadata({
        'outlineRevision': 1,
        'tocUpdates': [],
        'tocResolved': true,
      });
      expect(state.outlineStatus, 'error');
      expect(stored['outline'], [resolved]);
      await metadata({
        ...structure(2),
        'toc': [
          {...chapter, 'id': 'replacement', 'label': 'Changed'},
        ],
      });
      expect(stored['outline'], [resolved]);
      await metadata({
        'outlineRevision': 2,
        'tocResolved': true,
        'tocIncomplete': true,
        'tocUpdates': [
          {
            'id': 'replacement',
            'anchor': {'page': 4},
          },
        ],
      });
      expect(state.toc.single['anchor'], {'page': 4});
      expect(stored['outline'], [resolved]);
      await metadata({
        ...structure(3),
        'toc': [
          {...chapter, 'id': 'replacement', 'label': 'Changed'},
        ],
      });
      await metadata({
        'outlineRevision': 3,
        'tocUpdates': [
          {
            'id': 'replacement',
            'href': '5',
            'anchor': {'page': 5},
          },
        ],
        'tocResolved': true,
      });
      expect((stored['outline'] as List).single['anchor'], {'page': 5});
      await metadata({...structure(4), 'toc': []});
      expect(stored['outline'], isEmpty);
    },
  );

  test(
    'complete non-PDF and single-message outlines need no patch stream',
    () async {
      stored['format'] = 'epub';
      await metadata({
        ...structure(1),
        'toc': [
          {...chapter, 'href': 'ch.xhtml'},
        ],
      });
      expect((stored['outline'] as List).single['href'], 'ch.xhtml');
      stored['format'] = 'pdf';
      await metadata({
        'toc': [resolved],
      });
      expect(stored['outline'], [resolved]);
    },
  );

  test(
    'large outlines share their tree index across renderer batches',
    () async {
      const length = 8192;
      await metadata({
        'outlineRevision': 1,
        'tocOffset': 0,
        'tocComplete': true,
        'toc': [
          for (var i = 0; i < length; i++)
            {'id': 'n$i', 'label': 'Chapter $i', 'depth': i % 8},
        ],
      });
      final original = state;
      for (var offset = 0; offset < length; offset += 128) {
        await metadata({
          'outlineRevision': 1,
          'tocUpdates': [
            for (var i = offset; i < offset + 128; i++)
              {
                'id': 'n$i',
                'anchor': {'page': i},
              },
          ],
          'tocResolved': offset + 128 == length,
        });
        expect(state.outline.indices, same(original.outline.indices));
        if (offset == 0) {
          expect(state.outline.roots.last, same(original.outline.roots.last));
          expect(state.outline.roots.first.children.single.destination, {
            'page': 1,
          });
        }
      }
      expect(original.outline.roots.first.destination, isNull);
      expect(original.toc.last, isNot(contains('anchor')));
      expect(state.outline.byId['n8191']!.destination, {'page': 8191});
      expect((stored['outline'] as List).last['anchor'], {'page': 8191});
      expect(writes, 2);
      expect(publications, lessThanOrEqualTo(10));
    },
  );

  test(
    'repeated metadata and empty resolution do not rewrite a validated PDF',
    () async {
      final description = {
        'pages': 2,
        'labels': ['i', 'ii'],
        'toc': [],
        'outlineRevision': 2,
      };
      await metadata(description);
      await metadata(description);
      await metadata({
        'tocUpdates': [],
        'outlineRevision': 2,
        'tocResolved': true,
      });
      expect(writes, 1);
    },
  );

  test(
    'a replacement cancels queued destinations and ignores an older transfer',
    () async {
      Map<String, dynamic> outline(int revision) => {
        'outlineRevision': revision,
        'tocOffset': 0,
        'tocComplete': true,
        'toc': [
          for (var i = 0; i < 32; i++) {'id': 'n$i', 'label': '$revision'},
        ],
      };
      await metadata(outline(2));
      for (final id in ['n0', 'n1']) {
        await metadata({
          'outlineRevision': 2,
          'tocUpdates': [
            {
              'id': id,
              'anchor': {'page': 1},
            },
          ],
        });
      }
      await metadata(outline(3));
      await metadata(outline(2));
      await metadata({
        'outlineRevision': 2,
        'tocUpdates': [],
        'tocResolved': true,
      });
      await metadata({
        'outlineRevision': 3,
        'tocUpdates': [],
        'tocResolved': true,
      });
      expect(state.outline.ordered.first.title, '3');
      expect(state.outline.ordered.every((n) => n.destination == null), isTrue);
      expect(writes, 2);
    },
  );
}
