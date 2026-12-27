import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/reading/domain/reader_bridge.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/forwarding_store.dart';

class _Settings implements LocalSettingsStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, dynamic> value) async {}
}

class _GatedStore extends ForwardingStore {
  _GatedStore(super.inner);
  Future<void> Function()? beforePrepare;
  @override
  Future<T> execute<T>(StoreRequest<T> request) async {
    if (request is PreparePublication) await beforePrepare?.call();
    return super.execute(request);
  }
}

class _Fixture {
  _Fixture(this.root, this.store, this.container);
  final Directory root;
  final _GatedStore store;
  final ProviderContainer container;
  final dispatches = <Map>[];
  final sessions = <String>[];
  String first = '', second = '';
  bool failOpen = false;
  Future<void> Function(Map)? dispatch;
  ReaderController get reader =>
      container.read(readerControllerProvider.notifier);
  ReaderState get state => container.read(readerControllerProvider);
  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('busybooks-owned-jump-');
    final store = _GatedStore(
      await ReadingDataStore.open(p.join(root.path, 'profile')),
    );
    final container = ProviderContainer(
      overrides: [
        readingDataStoreProvider.overrideWithValue(store),
        startupAppSettingsProvider.overrideWithValue(
          await StartupAppSettings.load(_Settings()),
        ),
      ],
    );
    final f = _Fixture(root, store, container);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(readerChannel, (call) async {
          if (call.method == 'open') {
            f.sessions.add((call.arguments as Map)['session'] as String);
            if (f.failOpen) {
              throw PlatformException(code: 'fixture-open-failed');
            }
          }
          if (call.method == 'dispatch') {
            final command = jsonDecode(call.arguments as String) as Map;
            f.dispatches.add(command);
            await f.dispatch?.call(command);
            if (command['action'] == 'layoutVisibility') {
              scheduleMicrotask(
                () => f.event('layoutVisibility', {
                  'request': command['request'],
                  'revision': command['revision'],
                  'visible': command['visible'],
                }),
              );
            }
            if (command['action'] == 'flush') {
              scheduleMicrotask(
                () => f.event('flushed', {'request': command['request']}),
              );
            }
          }
          return null;
        });
    final bytes = await File('test/fixtures/text.pdf').readAsBytes();
    final workspace = container.read(workspaceControllerProvider.notifier);
    for (final name in ['first', 'second']) {
      final file = await File(p.join(root.path, '$name.pdf'))
          .writeAsBytes([...bytes, ...'\n% $name\n'.codeUnits]);
      final opened = await workspace.openPath(file.path);
      if (name == 'first') {
        f.first = opened.books.single.id;
      } else {
        f.second = opened.books.single.id;
      }
    }
    await f.reader.show(true);
    return f;
  }

  Future<void> event(
    String type, [
    Map<String, dynamic> data = const {},
    String? session,
  ]) async {
    if (type == 'opened' &&
        (session ?? reader.sessionId) == reader.sessionId &&
        state.bookId != null) {
      await reader.updateViewport(
        const Rect.fromLTWH(0, 0, 900, 650),
        bookId: state.bookId!,
      );
    }
    final done = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      readerChannel.name,
      readerChannel.codec.encodeMethodCall(
        MethodCall(
          'event',
          jsonEncode({
            'type': type,
            'session': session ?? reader.sessionId,
            ...data,
          }),
        ),
      ),
      (_) => done.complete(),
    );
    await done.future;
  }

  Future<void> ready() async {
    await event('ready');
    await event('opened');
  }

  Iterable<Map> get jumps => dispatches.where((d) => d['action'] == 'goto');
  Future<void> dispose() async {
    container.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(readerChannel, null);
    await store.close();
    await root.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a ready hidden pane keeps its exact jump until current measured bounds acknowledge reveal', () async {
    final f = await _Fixture.create();
    addTearDown(f.dispose);
    await f.reader.open(f.first);
    await f.ready();
    await f.reader.setWorkspaceVisible(false);
    final pending = f.reader.deferJump(
      bookId: f.first,
      anchor: {'page': 2},
      useCurrentOpening: true,
    );
    await f.reader.setWorkspaceVisible(true);
    expect(f.jumps, isEmpty);
    await f.reader.updateViewport(
      const Rect.fromLTWH(0, 0, 600, 650),
      bookId: f.first,
    );
    await pending.finished;
    expect(f.jumps.single['anchor'], {'page': 2});
    expect(f.jumps.single['session'], f.reader.sessionId);
    await f.reader.setWorkspaceVisible(true);
    expect(f.jumps, hasLength(1));
  });
  test('visible sidebar passage repeats source validation after queued native work', () async {
    final f = await _Fixture.create();
    addTearDown(f.dispose);
    await f.reader.open(f.first);
    await f.ready();
    expect(f.reader.interactive, isTrue);
    await f.store.execute(
      InsertAnnotation(
        ReadingAnnotation({
          'id': 'annotation-visible',
          'bookId': f.first,
          'annotationKind': 'bookmark',
          'text': '',
          'note': 'saved',
          'reference': 'Page 3',
          'anchor': {'page': 2},
          'color': 'yellow',
          'created': 1,
        }),
      ),
    );
    final transferEntered = Completer<void>(),
        transferProceed = Completer<void>();
    f.dispatch = (command) async {
      if (!transferEntered.isCompleted) {
        transferEntered.complete();
        await transferProceed.future;
      }
    };
    final transfer = f.reader.send('annotations', {
      'value': [
        {'text': 'x' * (readerBridgeFrameBytes * 2)},
      ],
    });
    await transferEntered.future;
    var validations = 0;
    final validated = Completer<void>();
    final jump = f.reader.navigateFromSidebar(
      {'page': 2},
      bookId: f.first,
      validateNavigation: () async {
        validations++;
        try {
          await f.store.execute(
            LoadAnnotation('annotation-visible', bookId: f.first),
          );
          if (!validated.isCompleted) validated.complete();
          return true;
        } on Object {
          return false;
        }
      },
    );
    await validated.future.timeout(const Duration(seconds: 5));
    await f.store.execute(DeleteAnnotation('annotation-visible'));
    transferProceed.complete();
    await transfer;
    await jump;
    expect(validations, greaterThanOrEqualTo(2));
    expect(f.jumps, isEmpty);
  });
  test(
    'failed target opening cannot donate its passage to another book',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final pending = f.reader.deferJump(bookId: f.first, anchor: {'page': 2});
      f.failOpen = true;
      await f.reader.open(f.first);
      expect(f.state.error, isNotNull);
      await pending.finished;
      f.failOpen = false;
      await f.reader.open(f.second);
      await f.ready();
      expect(f.state.bookId, f.second);
      expect(f.jumps, isEmpty);
    },
  );
  test('direct replacement drains the source session and keeps it on dispatch failure', () async {
    final f = await _Fixture.create();
    addTearDown(f.dispose);
    await f.reader.open(f.first);
    await f.ready();
    final source = f.reader.sessionId;
    f.dispatch = (command) async {
      if (command['action'] == 'cancelAppearance') {
        throw PlatformException(code: 'rejected');
      }
    };
    final pending = f.reader.deferJump(bookId: f.second, anchor: {'page': 1});
    await f.reader.open(f.second);
    await pending.finished;
    expect(f.reader.sessionId, source);
    expect(f.state.bookId, f.first);
    final rejected = f.state.failures[ReaderOperation.open]!;
    expect(rejected.session, source);
    expect(rejected.destination, f.second);
    expect(f.state.failuresFor(f.first), isEmpty);
    expect(f.state.failuresFor(f.second).single, same(rejected));
    expect(f.reader.interactive, isTrue);

    // A delayed Retry from the destination cannot reopen it after the
    // workspace has returned to the source, even with the same renderer.
    final workspace = f.container.read(workspaceControllerProvider.notifier);
    workspace.activateLoadedBook(f.first);
    f.dispatch = null;
    await f.reader.recover(rejected);
    expect(f.reader.sessionId, source);
    expect(f.state.bookId, f.first);
    expect(f.sessions, [source]);

    workspace.activateLoadedBook(f.second);
    f.dispatch = (command) async {
      if (command['action'] != 'flush') return;
      expect(command['session'], source);
      await f.event('location', {
        'anchor': {'page': 0, 'y': 0.7},
        'progress': 0.3,
      }, source);
    };
    await f.reader.open(f.second);
    expect(f.state.bookId, f.second);
    final stored = await f.store.execute(LoadBook(f.first));
    expect(stored.anchor, {'page': 0, 'y': 0.7});
    await f.ready();
    expect(f.jumps, isEmpty);
  });

  test(
    'switch before readiness rejects late opened and target anchor',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final pending = f.reader.deferJump(bookId: f.first, anchor: {'page': 2});
      await f.reader.open(f.first);
      await f.event('ready');
      final old = f.reader.sessionId;
      await f.reader.open(f.second);
      await pending.finished;
      await f.event('opened', const {}, old);
      await f.ready();
      expect(f.state.bookId, f.second);
      expect(f.jumps, isEmpty);
    },
  );
  test(
    'closing and reopening the same book abandons the old activation',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final pending = f.reader.deferJump(bookId: f.first, anchor: {'page': 2});
      await f.reader.open(f.first);
      await f.event('ready');
      await f.reader.close();
      await pending.finished;
      await f.reader.open(f.first);
      await f.ready();
      expect(f.jumps, isEmpty);
    },
  );
  test(
    'superseding opening of the same book does not inherit the activation',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      final pending = f.reader.deferJump(bookId: f.first, anchor: {'page': 2});
      await f.reader.open(f.first);
      await f.reader.open(f.first);
      await pending.finished;
      await f.ready();
      expect(f.jumps, isEmpty);
    },
  );
  test(
    'intentional already-loading handoff applies exactly once when visible',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      await f.reader.setWorkspaceVisible(false);
      await f.reader.open(f.first);
      final pending = f.reader.deferJump(bookId: f.first, anchor: {'page': 2});
      await f.ready();
      expect(f.jumps, isEmpty);
      await f.reader.setWorkspaceVisible(true);
      await pending.finished;
      expect(f.jumps.single['anchor'], {'page': 2});
      await f.reader.setWorkspaceVisible(true);
      expect(f.jumps, hasLength(1));
    },
  );
  test(
    'old reader visibility cannot abandon an unclaimed target passage',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      await f.reader.open(f.first);
      await f.ready();
      final pending = f.reader.deferJump(bookId: f.second, anchor: {'page': 2});
      await f.reader.setWorkspaceVisible(true);
      expect(f.jumps, isEmpty);
      await f.reader.open(f.second);
      await f.ready();
      await pending.finished;
      expect(f.state.bookId, f.second);
      expect(f.jumps.single['anchor'], {'page': 2});
      expect(f.jumps.single['session'], f.reader.sessionId);
    },
  );
  test(
    'same-book visibility waits for the claimed opening to pass preflight',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      await f.reader.open(f.first);
      await f.ready();
      final entered = Completer<void>(), proceed = Completer<void>();
      f.store.beforePrepare = () async {
        entered.complete();
        await proceed.future;
      };
      var validations = 0;
      final pending = f.reader.deferJump(
        bookId: f.first,
        anchor: {'page': 2},
        validate: () async {
          validations++;
          return true;
        },
      );
      final opening = f.reader.open(f.first);
      await entered.future;
      await f.reader.setWorkspaceVisible(true);
      expect(validations, 0);
      expect(f.jumps, isEmpty);
      proceed.complete();
      await opening;
      await pending.finished;
      expect(validations, greaterThanOrEqualTo(2));
      expect(f.jumps.single['anchor'], {'page': 2});
    },
  );
  test(
    'delayed retry close cannot hide or reopen a superseding book',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      await f.reader.open(f.first);
      await f.ready();
      final closing = Completer<void>(), proceed = Completer<void>();
      f.dispatch = (command) async {
        if (command['action'] == 'cancelAppearance' && !closing.isCompleted) {
          closing.complete();
          await proceed.future;
        }
      };
      final retry = f.reader.retry(f.first);
      await closing.future;
      await f.reader.open(f.second);
      await f.ready();
      final session = f.reader.sessionId;
      proceed.complete();
      await retry;
      expect(f.state.bookId, f.second);
      expect(f.reader.sessionId, session);
      expect(f.reader.interactive, isTrue);
      expect(f.sessions, hasLength(2));
    },
  );
  test(
    'deleted annotation is revalidated after readiness and queued native work',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.dispose);
      await f.store.execute(
        InsertAnnotation(
          ReadingAnnotation({
            'id': 'annotation-deferred',
            'bookId': f.first,
            'annotationKind': 'bookmark',
            'text': '',
            'note': 'saved',
            'reference': 'Page 3',
            'anchor': {'page': 2},
            'color': 'yellow',
            'created': 1,
          }),
        ),
      );
      final validated = Completer<void>();
      var validations = 0;
      final pending = f.reader.deferJump(
        bookId: f.first,
        anchor: {'page': 2},
        validate: () async {
          validations++;
          if (!validated.isCompleted) validated.complete();
          try {
            await f.store.execute(
              LoadAnnotation('annotation-deferred', bookId: f.first),
            );
            return true;
          } on Object {
            return false;
          }
        },
      );
      await f.reader.open(f.first);
      await f.event('ready');
      final transferEntered = Completer<void>(),
          transferProceed = Completer<void>();
      f.dispatch = (command) async {
        if (!transferEntered.isCompleted) {
          transferEntered.complete();
          await transferProceed.future;
        }
      };
      final transfer = f.reader.send('annotations', {
        'value': [
          {'text': 'x' * (readerBridgeFrameBytes * 2)},
        ],
      });
      await transferEntered.future;
      final opening = f.event('opened');
      await validated.future;
      await f.store.execute(DeleteAnnotation('annotation-deferred'));
      transferProceed.complete();
      await transfer;
      await opening;
      await pending.finished;
      expect(validations, greaterThanOrEqualTo(2));
      expect(f.jumps, isEmpty);
    },
  );
}
