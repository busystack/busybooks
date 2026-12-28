import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

import '../../support/reader_fixture.dart';

void main() {
  test('ready handshake followed by a stalled publication remains bounded and ignores late opened', () async {
    final f = await ReaderFixture.create(
      'text.pdf',
      startupTimeout: const Duration(milliseconds: 150),
    );
    try {
      final id = f.state.bookId!;
      await f.reader.close();
      await f.reader.open(id);
      await f.event('ready');
      expect(f.state.phase, 'opening');
      expect(f.state.ready, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(f.state.error, isNotNull);
      await f.event('opened');
      expect(f.state.ready, isFalse);
      await f.reader.close();
      await f.reader.open(id);
      await f.event('ready');
      await f.event('opened');
      expect(f.state.ready, isTrue);
      expect(f.state.error, isNull);
    } finally {
      await f.dispose();
    }
  });
  test('Notebook suspension rejects delayed ready/opened callbacks and resumes the same usable passage', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.event('location', {
        'anchor': {
          'page': 0,
          'point': [20, 40],
        },
        'progress': .2,
      });
      final location = f.state.location;
      f.calls.clear();
      await f.reader.suspend();
      expect(
        f.calls.lastWhere((c) => c.method == 'visible').arguments,
        isFalse,
      );
      await f.event('opened');
      await f.reader.show(true);
      await f.reader.open(f.state.bookId!);
      expect(f.state.location, location);
      expect(f.dispatches.where((m) => m['action'] == 'goto'), isEmpty);
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, isTrue);
    } finally {
      await f.dispose();
    }
  });
  test('position persistence failures retain readable surface and pending passage for retry', () async {
    late PersistenceFailure gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (store) => gate = PersistenceFailure(store),
    );
    try {
      await f.event('location', {
        'anchor': {
          'page': 0,
          'point': [20, 40],
        },
        'progress': .3,
      });
      await expectLater(f.reader.flush(), throwsA(isA<FileSystemException>()));
      expect(f.state.ready, isTrue);
      expect(f.state.error, isNull);
      expect(f.state.failures, contains(ReaderOperation.position));
      await f.reader.show(true);
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, isTrue);
      gate.fail = false;
      await f.reader.flush();
      expect(f.state.failures, isEmpty);
      expect(f.reader.book!.progress, .3);
    } finally {
      gate.fail = false;
      await f.dispose();
    }
  });
  test(
    'a missing native ready signal reports an error instead of staying blank',
    () async {
      final f = await ReaderFixture.create(
        'text.pdf',
        startupTimeout: const Duration(milliseconds: 150),
      );
      try {
        final id = f.state.bookId!;
        await f.reader.close();
        await f.reader.open(id);
        final opened =
            f.calls.lastWhere((call) => call.method == 'open').arguments as Map;
        expect(
          Uri.decodeQueryComponent(opened['loadingQuery'] as String),
          'Opening book',
        );
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(f.state.ready, isFalse);
        expect(f.state.error, contains('reader did not start'));
        expect(
          f.calls.lastWhere((call) => call.method == 'visible').arguments,
          isFalse,
        );
      } finally {
        await f.dispose();
      }
    },
  );
  test(
    'reader startup failures hide the native surface and preserve the error',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        await f.event('error', {'message': 'Renderer dependency failed'});
        expect(f.state.ready, isFalse);
        expect(f.state.error, 'Renderer dependency failed');
        expect(
          f.calls.lastWhere((call) => call.method == 'visible').arguments,
          isFalse,
        );
      } finally {
        await f.dispose();
      }
    },
  );
  test(
    'reader diagnostics retain readiness and log only the owning session',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      final previousDebugPrint = debugPrint;
      final diagnostics = <String>[];
      debugPrint = (String? message, {int? wrapWidth}) {
        diagnostics.add(message ?? '');
      };
      try {
        await f.event('diagnostic', {
          'session': 'obsolete',
          'stage': 'resize-observer',
          'message': 'Stale observation',
        });
        expect(diagnostics, isEmpty);
        await f.event('diagnostic', {
          'stage': 'resize-observer',
          'message':
              'ResizeObserver loop completed with undelivered notifications.',
        });
        expect(f.state.ready, isTrue);
        expect(f.state.error, isNull);
        expect(diagnostics.single, contains('resize-observer'));
        expect(diagnostics.single, contains(f.reader.sessionId));
        await f.event('error', {'message': 'Real script failure'});
        expect(f.state.ready, isFalse);
        expect(f.state.error, 'Real script failure');
      } finally {
        debugPrint = previousDebugPrint;
        await f.dispose();
      }
    },
  );
  test('preparing shared chrome transfers native focus without restoring the publication', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      f.calls.clear();
      expect(await f.reader.prepareChromeChange(), true);
      expect(
        f.calls.where((call) => call.method == 'dismissReaderControls'),
        isEmpty,
      );
      expect(
        f.calls.singleWhere((call) => call.method == 'focusChrome').arguments,
        {'session': f.reader.sessionId},
      );
      expect(f.dispatches.where((d) => d['action'] == 'focus'), isEmpty);
    } finally {
      await f.dispose();
    }
  });
  test('native focus handoff only runs on the visible ready reader', () async {
    final f = await ReaderFixture.create('fixed-layout.epub');
    try {
      f.calls.clear();
      await f.reader.send('focus');
      expect(f.calls.map((call) => call.method), ['focus', 'dispatch']);
      expect(f.dispatches.single['action'], 'focus');
      await f.reader.show(false);
      f.calls.clear();
      await f.reader.send('focus');
      expect(f.calls, isEmpty);
    } finally {
      await f.dispose();
    }
  });

  test('a recreated Dart controller cannot accept events from the previous native reader session', () async {
    final first = await ReaderFixture.create('reflowable.epub'),
        old = first.session;
    await first.dispose();
    final second = await ReaderFixture.create('text.pdf');
    try {
      expect(second.session, isNot(old));
      await second.event('location', {
        'session': old,
        'anchor': {'cfi': 'obsolete'},
        'progress': .8,
      });
      expect(second.state.location, isEmpty);
      expect(
        second.dispatches.every((m) => m['session'] == second.session),
        isTrue,
      );
    } finally {
      await second.dispose();
    }
  });
  test('thumbnail cache is bounded and stale native sessions cannot replace current content', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.checkedEvent('metadata', {'pages': 100});
      final png =
          'data:image/png;base64,${base64Encode(image.encodePng(image.Image(width: 4, height: 2)))}';
      for (var i = 0; i < 40; i++) {
        f.reader.requestThumbnailWindow([i]);
        await f.checkedEvent('thumbnail', {
          'page': i,
          'request': f.dispatches.lastWhere(
            (d) => d['action'] == 'thumbnailWindow',
          )['request'],
          'data': png,
          'width': 4,
          'height': 2,
        });
      }
      expect(f.state.thumbnails.length, 32);
      expect(f.state.thumbnails.containsKey(0), isFalse);
      await f.event('thumbnail', {
        'session': 'old',
        'page': 0,
        'data': 'stale',
      });
      expect(f.state.thumbnails.containsKey(0), isFalse);
    } finally {
      await f.dispose();
    }
  });

  for (final suspend in [true, false]) {
    test(
      '${suspend ? 'suspension' : 'close'} drains renderer work before hiding the native surface',
      () async {
        final f = await ReaderFixture.create('text.pdf');
        final entered = Completer<void>(), release = Completer<void>();
        Future<void>? transition;
        try {
          final id = f.state.bookId!;
          var visible = f.state.surfaceVisible;
          f.onNativeCall = (call) async {
            if (call.method == 'visible') visible = call.arguments as bool;
            if (call.method == 'dispatch' &&
                jsonDecode(call.arguments as String)['action'] == 'flush') {
              entered.complete();
              await release.future;
              // A busy PDF navigation/render publishes its final position
              // before acknowledging flush. Hiding WebKit first can stall the
              // animation frame that completes that work indefinitely.
              await f.event('location', {
                'anchor': {'page': 2},
                'progress': .75,
              });
            }
            return null;
          };
          transition = suspend ? f.reader.suspend() : f.reader.close();
          await entered.future;
          expect(visible, isTrue);
          expect(f.reader.suspended, isFalse);
          release.complete();
          await transition;
          final stored = await f.store.execute(LoadBook(id));
          expect(stored.anchor!['page'], 2);
          expect(visible, isFalse);
          if (suspend) expect(f.reader.suspended, isTrue);
        } finally {
          if (!release.isCompleted) release.complete();
          await transition;
          f.onNativeCall = null;
          await f.dispose();
        }
      },
    );
  }

  test(
    'stale or unowned flush replies cannot acknowledge a newer native drain',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      Future<void>? flushing;
      int? request;
      try {
        await f.reader.flush();
        final previous = f.dispatches.lastWhere(
          (d) => d['action'] == 'flush',
        )['request'];
        f.acknowledgeFlush = false;
        f.onDispatch = (command) async {
          if (command['action'] == 'flush') request = command['request'] as int;
        };
        var completed = false;
        flushing = f.reader.flush().then((_) => completed = true);
        await waitForReader(() => request != null);
        expect(request, isNot(previous));
        for (final reply in [previous, request! + 1, null]) {
          await f.event('flushed', {'request': reply});
          await Future<void>.delayed(Duration.zero);
          expect(completed, isFalse);
        }
        await f.event('flushed', {'request': request});
        await flushing;
        expect(completed, isTrue);
      } finally {
        if (request != null) await f.event('flushed', {'request': request});
        await flushing;
        f.acknowledgeFlush = true;
        f.onDispatch = null;
        await f.dispose();
      }
    },
  );

  test(
    'concurrent flush and suspension share the renderer acknowledgement',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      final entered = Completer<void>(), release = Completer<void>();
      Future<void>? saving, suspending;
      try {
        var requests = 0;
        f.onNativeCall = (call) async {
          if (call.method == 'dispatch' &&
              jsonDecode(call.arguments as String)['action'] == 'flush') {
            requests++;
            if (!entered.isCompleted) entered.complete();
            await release.future;
          }
          return null;
        };
        saving = f.reader.flush();
        await entered.future;
        suspending = f.reader.suspend();
        await Future<void>.delayed(Duration.zero);
        expect(requests, 1);
        release.complete();
        await Future.wait([saving, suspending]);
        expect(requests, 1);
        expect(f.reader.suspended, isTrue);
        expect(f.state.surfaceVisible, isFalse);
      } finally {
        if (!release.isCompleted) release.complete();
        await saving;
        await suspending;
        f.onNativeCall = null;
        await f.dispose();
      }
    },
  );

  test('suspended renderer is sealed while Notebook edits still flush before close', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.event('location', {
        'anchor': {'page': 0},
      });
      await f.reader.toggleBookmark(note: 'Saved baseline');
      final annotation = f.reader.annotations.single;
      await f.reader.suspend();
      f.notes.edit(annotation, 'Notebook edit after suspension\n日本語');
      f.onNativeCall = (call) async {
        if (call.method == 'dispatch' &&
            jsonDecode(call.arguments as String)['action'] == 'flush') {
          throw StateError('Hidden renderer must not require another frame');
        }
        return null;
      };
      await f.reader.flush();
      await f.reader.close();
      final records = await f.store.execute(LoadAnnotations(annotation.bookId));
      expect(records.single.note, 'Notebook edit after suspension\n日本語');
    } finally {
      f.onNativeCall = null;
      await f.dispose();
    }
  });

  test(
    'failed suspension flush keeps the reader available and can be retried',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      try {
        f.onNativeCall = (call) async {
          if (call.method == 'dispatch' &&
              jsonDecode(call.arguments as String)['action'] == 'flush') {
            throw PlatformException(code: 'fixture-flush');
          }
          return null;
        };
        await expectLater(
          f.reader.suspend(),
          throwsA(isA<PlatformException>()),
        );
        expect(f.reader.suspended, isFalse);
        expect(f.state.surfaceVisible, isTrue);
        f.onNativeCall = null;
        await f.reader.suspend();
        expect(f.reader.suspended, isTrue);
        expect(f.state.surfaceVisible, isFalse);
      } finally {
        f.onNativeCall = null;
        await f.dispose();
      }
    },
  );
}
