import 'dart:async';

import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/publication_search.dart';
import 'package:busybooks/src/reading/application/reader_state.dart';
import 'package:busybooks/src/reading/application/reader_transport.dart';
import 'package:busybooks/src/reading/application/reading_position_writer.dart';
import 'package:busybooks/src/reading/application/thumbnail_window.dart';
import 'package:busybooks/src/reading/domain/publication_outline.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'reader snapshots own nested renderer data and share unchanged values',
    () {
      final point = [10, 20];
      final anchor = {'page': 0, 'point': point};
      final event = {'text': 'First', 'anchor': anchor};
      final chapter = {'id': 'chapter', 'label': 'Chapter', 'anchor': anchor};
      final labels = ['i', 'ii'];
      final outline = PublicationOutline.fromRecords([chapter], pdf: true);
      final state = const ReaderState(ready: true).copy(
        location: event,
        selection: event,
        toc: [chapter],
        outline: outline,
        labels: labels,
        panel: ReaderPanel(
          bookId: 'pdf',
          session: 'test',
          presentation: 1,
          lookup: event,
        ),
      );
      point[0] = 99;
      event['text'] = 'Changed';
      labels.clear();
      expect(state.labels, ['i', 'ii']);
      expect(() => state.labels.clear(), throwsUnsupportedError);
      expect(state.selection!['text'], 'First');
      expect(state.panel!.lookup['text'], 'First');
      for (final saved in [
        state.location['anchor'],
        state.selection!['anchor'],
        state.toc.single['anchor'],
        state.panel!.lookup['anchor'],
        state.outline.ordered.single.destination,
      ]) {
        expect(saved['point'], [10, 20]);
        expect(() => saved['point'][0] = 99, throwsUnsupportedError);
      }
      final next = state.copy(surfaceVisible: true);
      expect(next.toc, same(state.toc));
      expect(next.labels, same(state.labels));
      expect(next.location, same(state.location));
      expect(next.selection, same(state.selection));
    },
  );

  group('ReaderTransport', () {
    test(
      'overlapping drains share a request and ignore stale replies',
      () async {
        final transport = ReaderTransport(session: () => 'reader');
        final requests = <int>[];
        Future<void> send(int request) async => requests.add(request);
        final first = transport.flush(send);
        expect(transport.flush(send), same(first));
        transport.flushed(requests.single);
        await first;
        final second = transport.flush(send);
        expect(requests, hasLength(2));
        transport.flushed(requests.first);
        transport.deliveryFailed(StateError('delivery failed'));
        await expectLater(second, throwsStateError);
        transport.clearDeliveryFailure();
        final retry = transport.flush(send);
        transport.flushed(requests.last);
        await retry;
      },
    );

    test(
      'a failed event reports to its caller and releases the queue',
      () async {
        final transport = ReaderTransport(session: () => 'reader');
        final order = <int>[];
        final failure = transport.enqueue(() async {
          order.add(1);
          throw StateError('event rejected');
        });
        final next = transport.enqueue(() async => order.add(2));
        await expectLater(failure, throwsStateError);
        await next;
        expect(order, [1, 2]);
      },
    );
  });

  group('ReadingPositionWriter', () {
    ReadingPosition position(int page) =>
        ReadingPosition(anchor: {'page': page}, progress: page / 10);

    test(
      'concurrent flushes join autosave and drain newer positions in order',
      () async {
        final started = Completer<void>(), saved = Completer<void>();
        final writes = <(String, int)>[];
        final writer = ReadingPositionWriter(
          delay: Duration.zero,
          onResult: (_, error) => expect(error, isNull),
          save: (id, value) async {
            writes.add((id, value.anchor['page'] as int));
            if (!started.isCompleted) {
              started.complete();
              await saved.future;
            }
          },
        );
        addTearDown(writer.dispose);
        writer.record('a', position(1));
        await started.future;
        final first = writer.flush(), second = writer.flush();
        writer.record('a', position(2));
        writer.record('a', position(3));
        writer.record('b', position(4));
        expect(writes, [('a', 1)]);
        saved.complete();
        await Future.wait([first, second]);
        expect(writes, [('a', 1), ('a', 3), ('b', 4)]);
      },
    );

    test('a failed write retains the newest position for retry', () async {
      final gate = Completer<void>();
      final warnings = <Object?>[];
      final writes = <int>[];
      final writer = ReadingPositionWriter(
        onResult: (id, error) {
          expect(id, 'a');
          warnings.add(error);
        },
        save: (_, value) async {
          writes.add(value.anchor['page'] as int);
          if (writes.length == 1) await gate.future;
        },
      );
      addTearDown(writer.dispose);
      writer.record('a', position(1));
      final failed = expectLater(writer.flush(), throwsStateError);
      writer.record('a', position(5));
      gate.completeError(StateError('offline'));
      await failed;
      expect(warnings.single, isA<StateError>());
      await writer.flush();
      await writer.flush();
      expect(warnings.last, isNull);
      expect(writes, [1, 5]);
    });
  });

  group('PublicationSearch', () {
    late PublicationSearch search;
    late PublicationSearchState state;
    late String session;

    PublicationSearch create(
      Future<void> Function(String, Map<String, dynamic>) send, {
      Duration timeout = const Duration(seconds: 60),
    }) {
      state = const PublicationSearchState();
      session = 's1';
      search = PublicationSearch(
        session: () => session,
        canSearch: () => true,
        read: () => state,
        publish: (next) => state = next,
        timeout: timeout,
        send: send,
      );
      addTearDown(search.invalidate);
      return search;
    }

    test(
      'all waiters follow their own query across a late send failure',
      () async {
        final gate = Completer<void>();
        create((action, args) async {
          if (action == 'search' && args['query'] == 'old') await gate.future;
        });
        search.start('old');
        final previous = search.revision;
        final old = [search.wait(), search.wait()];
        search.start('new');
        final current = [search.wait(), search.wait()];
        gate.completeError(StateError('old send failed'));
        expect(await Future.wait(old), [false, false]);
        expect(
          search.accept({
            'type': 'searchDone',
            'session': session,
            'queryId': previous,
          }),
          isFalse,
        );
        expect(state.searching, isTrue);
        expect(
          search.accept({
            'type': 'searchDone',
            'session': session,
            'queryId': search.revision,
          }),
          isTrue,
        );
        expect(await Future.wait(current), [true, true]);
        expect(state.phase, SearchPhase.done);
      },
    );

    test(
      'a timeout releases a retired session without changing the replacement',
      () async {
        create((_, _) async {}, timeout: Duration.zero);
        search.start('stale');
        final done = search.wait();
        session = 's2';
        state = const PublicationSearchState();
        expect(await done, isFalse);
        expect(state.phase, SearchPhase.idle);
      },
    );

    test(
      'a timeout ends the query and rejects late renderer replies',
      () async {
        create((_, _) async {}, timeout: Duration.zero);
        search.start('wait');
        expect(await search.wait(), isFalse);
        expect(state.phase, SearchPhase.error);
        expect(
          search.accept({
            'type': 'searchDone',
            'session': session,
            'queryId': search.revision,
          }),
          isFalse,
        );
      },
    );

    test(
      'cancelling a previous session cannot clear a replacement query',
      () async {
        final gate = Completer<void>();
        var blockCancel = false;
        create((action, _) async {
          if (blockCancel && action == 'cancelSearch') await gate.future;
        });
        search.start('one');
        final done = search.wait();
        blockCancel = true;
        final cancelled = search.cancel(ready: true);
        expect(await done, isFalse);
        session = 's2';
        blockCancel = false;
        search.start('two');
        gate.complete();
        await cancelled;
        expect(state.query, 'two');
        expect(state.searching, isTrue);
        expect(
          search.accept({
            'type': 'match',
            'session': 's1',
            'queryId': search.revision,
          }),
          isFalse,
        );
        expect(state.matches, isEmpty);
      },
    );
  });

  test(
    'a retired thumbnail request cannot fail the replacement window',
    () async {
      var state = const ThumbnailState();
      final first = Completer<void>();
      final window = ThumbnailWindow(
        send: (_, args) async {
          if (args['request'] == 1) await first.future;
        },
        read: () => state,
        publish: (value) => state = value,
        failure: () => 'failed',
      );
      window.request([0], count: 3, enabled: true, interactive: true);
      window.request([2], count: 3, enabled: true, interactive: true);
      first.completeError(StateError('stale'));
      await Future<void>.delayed(Duration.zero);
      expect(
        window.accept({'type': 'thumbnailError', 'page': 2, 'request': 1}),
        isFalse,
      );
      expect(state.pending, {2});
      expect(state.errors, isEmpty);
      expect(
        window.accept({'type': 'thumbnailError', 'page': 2, 'request': 2}),
        isTrue,
      );
      expect(state.pending, isEmpty);
      expect(state.errors, {2: 'failed'});
    },
  );
}
