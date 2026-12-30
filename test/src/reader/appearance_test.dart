import 'dart:async';
import 'dart:io';

import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/core/reading_preferences.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/core/typography.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  testWidgets('appearance and position banners retry only their own writes', (
    tester,
  ) async {
    late ReaderFixture f;
    late AnnotationStoreGate gate;
    await runWorkerAction(tester, () async {
      f = await ReaderFixture.create(
        'reflowable.epub',
        windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        wrapStore: (store) => gate = AnnotationStoreGate(store),
      );
    });
    try {
      // Pump the real worker while the loading indicator animates.
      // The reading surface can mount before its session is interactive.
      await mountHeaderApplication(
        tester,
        f,
        '/read/${f.state.bookId}',
        settle: false,
      );
      await pumpUntilWorker(tester, () => f.reader.interactive);
      await runWorkerAction(tester, () async {
        gate.failAppearance = gate.failPosition = true;
        await expectLater(
          f.reader.setAppearance({
            'font': {'family': 'Retry me'},
            'publisher': false,
          }),
          throwsA(isA<FileSystemException>()),
        );
        await f.event('location', {
          'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
          'progress': 0.4,
        });
        await expectLater(
          f.reader.flush(),
          throwsA(isA<FileSystemException>()),
        );
      }, settle: false);
      Finder retry(ReaderOperation operation) => find.descendant(
        of: find.byKey(ValueKey(operation)),
        matching: find.text('Retry'),
      );
      await pumpUntilWorker(
        tester,
        () => retry(ReaderOperation.position).evaluate().isNotEmpty,
      );
      expect(retry(ReaderOperation.appearance), findsOneWidget);
      expect(find.textContaining('Injected'), findsNothing);
      expect(f.container.read(workspaceControllerProvider).error, isNull);
      final failed = f.state.failures[ReaderOperation.appearance]!;
      final attempts = gate.calls.where((type) => type == UpdateBook).length;
      gate.failPosition = false;
      await tester.tap(retry(ReaderOperation.position));
      await pumpUntilWorker(
        tester,
        () => !f.state.failures.containsKey(ReaderOperation.position),
      );
      expect(f.reader.book!.progress, 0.4);
      expect(f.state.failures[ReaderOperation.appearance], same(failed));
      expect(f.reader.book!.appearance, isNull);
      // A fresh position write must leave the failed appearance change alone.
      await runWorkerAction(tester, () async {
        await f.checkedEvent('location', {
          'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:9)', 'index': 0},
          'progress': 0.6,
        });
        await f.reader.flush();
        final stored = await gate.execute(LoadBook(f.state.bookId!));
        expect(stored.progress, 0.6);
        expect(stored.appearance, isNull);
      });
      expect(f.state.failures[ReaderOperation.appearance], same(failed));
      expect(
        gate.calls.where((type) => type == UpdateBook),
        hasLength(attempts),
      );
      expect(f.reader.appearance['font'], 'serif');
      expect(retry(ReaderOperation.appearance), findsOneWidget);
      gate.failAppearance = false;
      final flushes = f.dispatches.where((d) => d['action'] == 'flush').length;
      await tester.tap(retry(ReaderOperation.appearance));
      await pumpUntilWorker(tester, () => f.reader.book!.appearance != null);
      expect(f.state.failures, isEmpty);
      expect(f.reader.appearance['font'], {'family': 'Retry me'});
      expect(f.dispatches.where((d) => d['action'] == 'flush').length, flushes);
      final writes = gate.calls.where((action) => action == UpdateBook).length;
      await runWorkerAction(tester, () => f.reader.recover(failed));
      expect(gate.calls.where((action) => action == UpdateBook).length, writes);
    } finally {
      gate.failAppearance = gate.failPosition = false;
      await disposeHeaderApplication(tester, f);
    }
  });

  test(
    'a newer choice wins over retained-reader reconciliation and late results',
    () async {
      final f = await ReaderFixture.create('reflowable.epub');
      try {
        await f.reader.setAppearance({
          'font': {'family': 'A'},
          'publisher': false,
        });
        final pending = Completer<Map>(), reconcile = Completer<Map>();
        f.onDispatch = (command) async {
          if (command['action'] != 'appearance' || command['request'] == null) {
            return;
          }
          final family = ((command['value'] as Map)['font'] as Map)['family'];
          if (family == 'B') {
            pending.complete(command);
          } else if (family == 'A') {
            reconcile.complete(command);
          } else {
            scheduleMicrotask(
              () =>
                  f.event('appearanceResult', {'request': command['request']}),
            );
          }
        };
        final b = f.reader.setAppearance({
          'font': {'family': 'B'},
        });
        await pending.future;
        await f.reader.show(false);
        await b;
        final showing = f.reader.show(true), old = await reconcile.future;
        await f.reader.setAppearance({
          'font': {'family': 'C'},
        });
        await showing;
        await f.event('appearanceResult', {
          'request': old['request'],
          'cancelled': true,
          'message': 'Late cancellation',
        });
        expect(f.reader.appearance['font'], {'family': 'C'});
        expect(
          (await f.store.execute(LoadBook(f.state.bookId!)))
              .appearance!['font'],
          {'family': 'C'},
        );
        expect(f.state.failures, isEmpty);
      } finally {
        f.onDispatch = null;
        await f.dispose();
      }
    },
  );
  test(
    'a stale appearance retry cannot replace a newer edit in flight',
    () async {
      late AnnotationStoreGate gate;
      final f = await ReaderFixture.create(
        'reflowable.epub',
        wrapStore: (db) => gate = AnnotationStoreGate(db),
      );
      try {
        gate.failAppearance = true;
        await expectLater(
          f.reader.setAppearance({'size': 22}),
          throwsA(isA<FileSystemException>()),
        );
        final old = f.state.failures[ReaderOperation.appearance]!;
        gate.failAppearance = false;
        gate.appearanceEntered = Completer<void>();
        gate.appearanceProceed = Completer<void>();
        final saving = f.reader.setAppearance({'size': 26});
        await gate.appearanceEntered!.future;
        final stale = f.reader.recover(old);
        gate.appearanceProceed!.complete();
        await Future.wait([saving, stale]);
        expect(f.reader.appearance['size'], 26);
        expect(f.state.failures, isEmpty);
      } finally {
        if (gate.appearanceProceed?.isCompleted == false) {
          gate.appearanceProceed!.complete();
        }
        await f.dispose();
      }
    },
  );
  test('failed retained reconciliation stays hidden and can retry without changing the book', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      final pending = Completer<Map>();
      f.onDispatch = (command) async {
        if (command['action'] == 'appearance' && command['request'] != null) {
          pending.complete(command);
        }
      };
      final change = f.reader.setAppearance({
        'font': {'family': 'B'},
        'publisher': false,
      });
      await pending.future;
      await f.reader.show(false);
      await change;
      f.onDispatch = (command) async {
        if (command['action'] == 'appearance' && command['request'] != null) {
          scheduleMicrotask(
            () => f.event('appearanceResult', {
              'request': command['request'],
              'message': 'Controlled rendering failure',
            }),
          );
        }
      };
      await f.reader.show(true);
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, false);
      expect(f.state.failures, contains(ReaderOperation.reconcile));
      expect(f.reader.appearance['font'], 'serif');
      f.onDispatch = null;
      await f.reader.recover(f.state.failures[ReaderOperation.reconcile]!);
      expect(f.state.failures, isEmpty);
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, true);
      expect(
        (await f.store.execute(LoadBook(f.state.bookId!))).appearance,
        isNull,
      );
    } finally {
      f.onDispatch = null;
      await f.dispose();
    }
  });
  test('hide and return reconcile the committed appearance before revealing the retained reader', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      await f.reader.setAppearance({
        'font': {'family': 'A'},
        'publisher': false,
      });
      const anchor = {'cfi': 'epubcfi(/6/2!/4/8/1:6)', 'index': 0};
      await f.event('location', {'anchor': anchor, 'progress': .3});
      final entered = Completer<Map>(), returning = Completer<Map>();
      Object? displayed = {'family': 'A'};
      f.onDispatch = (command) async {
        if (command['action'] != 'appearance' || command['request'] == null) {
          return;
        }
        displayed = (command['value'] as Map)['font'];
        if ((displayed as Map)['family'] == 'B') {
          entered.complete(command);
        } else {
          returning.complete(command);
        }
      };
      final changing = f.reader.setAppearance({
        'font': {'family': 'B'},
      });
      final pending = await entered.future;
      await f.reader.show(false);
      await changing;
      expect(f.reader.appearance['font'], {'family': 'A'});
      final showing = f.reader.show(true);
      final reconcile = await returning.future;
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, false);
      expect(displayed, {'family': 'A'});
      await f.event('appearanceResult', {'request': reconcile['request']});
      await showing;
      await f.event('appearanceResult', {'request': pending['request']});
      expect(f.calls.lastWhere((c) => c.method == 'visible').arguments, true);
      expect(f.reader.appearance['font'], {'family': 'A'});
      expect(
        (await f.store.execute(LoadBook(f.state.bookId!))).appearance!['font'],
        {'family': 'A'},
      );
      expect(f.state.location['anchor'], anchor);
      expect(f.state.location['progress'], .3);
    } finally {
      f.onDispatch = null;
      await f.dispose();
    }
  });
  test('font work is cancelled by switching books, leaving Reading and closing the application', () async {
    for (final transition in ['book', 'hidden', 'close']) {
      final f = await ReaderFixture.create('reflowable.epub');
      final entered = Completer<Map>();
      f.onDispatch = (command) async {
        if (command['action'] == 'appearance' &&
            command['request'] != null &&
            !entered.isCompleted) {
          entered.complete(command);
        }
      };
      try {
        final originalId = f.state.bookId;
        final update = f.reader.setAppearance({
          'font': {'family': 'Pending'},
          'publisher': false,
        });
        final old = await entered.future, oldSession = f.session;
        if (transition == 'book') {
          final workspace = await f.container
              .read(workspaceControllerProvider.notifier)
              .openPath(p.absolute('test/fixtures/text.pdf'));
          await f.reader.open(workspace.books.single.id);
        } else if (transition == 'hidden') {
          await f.reader.show(false);
        } else {
          await f.reader.close();
        }
        await update;
        await f.event('appearanceResult', {
          'session': oldSession,
          'request': old['request'],
        });
        expect(
          (await f.store.execute(LoadBook(originalId!))).appearance,
          isNull,
        );
        expect(f.reader.appearance['font'], 'serif');
        if (transition == 'book') expect(f.state.bookId, isNot(originalId));
      } finally {
        f.onDispatch = null;
        await f.dispose();
      }
    }
  });
  test('appearance writes serialize and a failed save restores the committed renderer choice', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'reflowable.epub',
      wrapStore: (store) => gate = AnnotationStoreGate(store),
    );
    try {
      gate.appearanceEntered = Completer<void>();
      gate.appearanceProceed = Completer<void>();
      final a = f.reader.setAppearance({
        'font': {'family': 'A'},
        'publisher': false,
      });
      await gate.appearanceEntered!.future;
      final b = f.reader.setAppearance({
        'font': {'family': 'B'},
        'publisher': false,
      });
      gate.appearanceProceed!.complete();
      await Future.wait([a, b]);
      expect(f.reader.appearance['font'], {'family': 'B'});
      gate.appearanceProceed = null;
      gate.failAppearance = true;
      await expectLater(
        f.reader.setAppearance({
          'font': {'family': 'C'},
          'publisher': false,
        }),
        throwsA(isA<FileSystemException>()),
      );
      expect(f.reader.appearance['font'], {'family': 'B'});
      final rendered = f.dispatches.lastWhere(
        (c) => c['action'] == 'appearance',
      );
      expect((rendered['value'] as Map)['font'], {'family': 'B'});
      expect(f.state.failures, contains(ReaderOperation.appearance));
    } finally {
      gate.failAppearance = false;
      await f.dispose();
    }
  });

  test('typography capability is supplied by the renderer; loading, fixed and failed readers reject replacement', () async {
    final f = await ReaderFixture.create('reflowable.epub', initialize: false);
    try {
      expect(f.reader.typographyCapabilities.fontFamily, false);
      await expectLater(
        f.reader.setAppearance({
          'font': {'family': 'Named'},
        }),
        throwsStateError,
      );
      await f.event('ready');
      await f.event('opened', {
        'typography': const TypographyCapabilities(fontFamily: true).toJson(),
      });
      await f.reader.show(true);
      expect(f.reader.typographyCapabilities.fontFamily, true);
      expect(f.reader.typographyCapabilities.textMetrics, false);
      await f.reader.setAppearance({
        'font': {'family': 'Named'},
      });
      expect(f.reader.appearance['font'], {'family': 'Named'});
      await expectLater(f.reader.setAppearance({'size': 24}), throwsStateError);
      await f.event('metadata', {
        'typography': TypographyCapabilities.none.toJson(),
      });
      await expectLater(
        f.reader.setAppearance({'font': 'monospace'}),
        throwsStateError,
      );
      await f.event('error', {'message': 'Unavailable renderer'});
      expect(f.reader.typographyCapabilities.fontFamily, false);
      await expectLater(
        f.reader.setAppearance({'font': 'serif'}),
        throwsStateError,
      );
    } finally {
      await f.dispose();
    }
  });
  test('rapid font A→B→C persists only the newest revision and ignores older acknowledgements', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    final entered = Completer<Map>();
    f.onDispatch = (command) async {
      if (command['action'] != 'appearance' || command['request'] == null) {
        return;
      }
      if (!entered.isCompleted) {
        entered.complete(command);
      } else {
        scheduleMicrotask(
          () => f.event('appearanceResult', {'request': command['request']}),
        );
      }
    };
    try {
      final a = f.reader.setAppearance({
        'font': {'family': 'A'},
        'publisher': false,
      });
      final old = await entered.future;
      final b = f.reader.setAppearance({
        'font': {'family': 'B'},
        'publisher': false,
      });
      final c = f.reader.setAppearance({
        'font': {'family': 'C'},
        'publisher': false,
      });
      await Future.wait([a, b, c]);
      await f.event('appearanceResult', {'request': old['request']});
      expect(f.reader.appearance['font'], {'family': 'C'});
      final stored = await f.store.execute(LoadBook(f.state.bookId!));
      expect((stored.appearance as Map)['font'], {'family': 'C'});
      expect(f.reader.appearance['size'], 20);
      expect(
        f.acceptedDispatches
            .where((c) => c['action'] == 'appearance' && c['request'] != null)
            .length,
        2,
      );
    } finally {
      await f.dispose();
    }
  });
  test('reset during a font update wins, explicit defaults retain their captured revision, and publisher remembers the family', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    final entered = Completer<Map>();
    f.onDispatch = (command) async {
      if (command['action'] != 'appearance' || command['request'] == null) {
        return;
      }
      if (!entered.isCompleted) {
        entered.complete(command);
      } else {
        scheduleMicrotask(
          () => f.event('appearanceResult', {'request': command['request']}),
        );
      }
    };
    try {
      final a = f.reader.setAppearance({
        'font': {'family': 'A'},
        'publisher': false,
      });
      await entered.future;
      await f.reader.resetAppearance();
      await a;
      expect(f.reader.book!.appearance, isNull);
      await f.reader.setAppearance({
        'font': {'family': 'B'},
        'publisher': false,
      });
      await f.reader.setAppearance({'publisher': true});
      expect(f.reader.appearance['font'], {'family': 'B'});
      await f.reader.setAppearance({}, defaults: true);
      expect(
        f.container
            .read(appSettingsControllerProvider)
            .appearanceFor(ReadingProfile.reflowable)['font'],
        {'family': 'B'},
      );
      await f.reader.setAppearance({
        'font': {'family': 'C'},
        'publisher': false,
      });
      expect(
        f.container
            .read(appSettingsControllerProvider)
            .appearanceFor(ReadingProfile.reflowable)['font'],
        {'family': 'B'},
      );
      await f.reader.resetAppearance();
      expect(f.reader.appearance['font'], {'family': 'B'});
      expect(f.reader.appearance['publisher'], true);
    } finally {
      await f.dispose();
    }
  });
  test('renderer failure leaves the saved choice intact and a retry is recoverable', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    var fail = true;
    f.onDispatch = (command) async {
      if (command['action'] == 'appearance' && command['request'] != null) {
        scheduleMicrotask(
          () => f.event('appearanceResult', {
            'request': command['request'],
            if (fail && (command['value'] as Map)['publisher'] == false)
              'message': 'Injected local-face failure',
          }),
        );
      }
    };
    try {
      await expectLater(
        f.reader.setAppearance({
          'font': {'family': 'A'},
          'publisher': false,
        }),
        throwsStateError,
      );
      expect(f.reader.book!.appearance, isNull);
      expect(f.state.failures, contains(ReaderOperation.appearance));
      fail = false;
      await f.reader.setAppearance({
        'font': {'family': 'A'},
        'publisher': false,
      });
      expect(f.reader.appearance['font'], {'family': 'A'});
    } finally {
      await f.dispose();
    }
  });

  testWidgets(
    'appearance header and command use checked primary native menus and reject a closed owner',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.event('metadata', {'fixed': true});
      });
      List<Map>? rows;
      Map? payload;
      Completer<int?>? delayed;
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(nativeMenuChannelName),
              (call) async {
                if (call.method == 'dismiss') return true;
                if (call.method != 'show') return null;
                payload = call.arguments as Map;
                rows = nativeLeaves(payload!['entries'] as List);
                return delayed?.future ??
                    rows!.indexWhere((e) => e['label'] == 'Sepia');
              },
            );
        f.calls.clear();
        await tester.tap(headerButton('View Options'));
        await pumpUntilWorker(tester, () => rows != null);
        await pumpUntilWorker(
          tester,
          () => f.reader.appearance['color'] == 'sepia',
        );
        expect(
          rows!.singleWhere((row) => row['label'] == 'Fit width')['selected'],
          true,
        );
        expect(
          rows!.singleWhere((row) => row['label'] == 'Rotation')['children'],
          isNotEmpty,
        );
        expect((payload!['anchor'] as Map)['width'], greaterThan(1));
        expect(f.calls.where((call) => call.method == 'popover'), isEmpty);
        rows = null;
        delayed = Completer<int?>();
        var done = false;
        final opening = appCommands(tester)
            .execute(BusyBooksCommandIds.appearance)
            .then((_) => done = true);
        await pumpUntilWorker(tester, () => rows != null);
        expect(
          rows!.singleWhere((row) => row['label'] == 'Sepia')['selected'],
          true,
        );
        await runWorkerAction(tester, () => f.reader.show(false));
        delayed.complete(rows!.indexWhere((row) => row['label'] == 'Dark'));
        await pumpUntilWorker(tester, () => done);
        await opening;
        expect(f.reader.appearance['color'], 'sepia');
      } finally {
        if (delayed != null && !delayed.isCompleted) delayed.complete();
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'closed appearance menu releases publication input while a preference write is pending',
    (tester) async {
      late ReaderFixture f;
      late AnnotationStoreGate gate;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          wrapStore: (store) => gate = AnnotationStoreGate(store),
        );
        await f.event('metadata', {'fixed': true});
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        gate.appearanceEntered = Completer<void>();
        gate.appearanceProceed = Completer<void>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(nativeMenuChannelName),
              (call) async {
                if (call.method != 'show') return null;
                final entries = nativeLeaves(
                  (call.arguments as Map)['entries'] as List,
                );
                return entries.indexWhere((entry) => entry['label'] == 'Sepia');
              },
            );
        await tester.tap(headerButton('View Options'));
        await pumpUntilWorker(
          tester,
          () => gate.appearanceEntered!.isCompleted,
        );
        final request = {
          'session': f.reader.sessionId,
          'presentation': f.reader.presentationId,
          'focusRevision': f.reader.focusRevision,
        };
        expect(f.reader.ownsContentFocus(request), true);
        f.calls.clear();
        await runWorkerAction(tester, () => f.reader.send('focus'));
        expect(f.calls.where((call) => call.method == 'focus'), hasLength(1));
        gate.appearanceProceed!.complete();
        await pumpUntilWorker(
          tester,
          () => f.reader.appearance['color'] == 'sepia',
        );
      } finally {
        if (gate.appearanceProceed != null &&
            !gate.appearanceProceed!.isCompleted) {
          gate.appearanceProceed!.complete();
        }
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  test('appearance menu excludes queued publication focus and shortcut input until dismissal', () async {
    final f = await ReaderFixture.create('text.pdf');
    final events = <Map>[];
    final subscription = f.reader.events.stream.listen(events.add);
    try {
      final owner = await f.reader.controls.prepareAppearanceMenu(
        dismiss: () async {},
      );
      expect(owner, isNotNull);
      f.calls.clear();
      final request = {
        'session': f.reader.sessionId,
        'presentation': f.reader.presentationId,
        'focusRevision': f.reader.focusRevision,
      };
      expect(f.reader.ownsFocusRequest(request), false);
      expect(f.reader.ownsContentFocus(request), false);
      await f.reader.focusPublication(isCurrent: () => true);
      await f.reader.send('focus');
      await f.reader.focusChrome();
      await f.event('key', {'key': 'F9'});
      expect(
        f.calls.where(
          (call) => call.method == 'focus' || call.method == 'focusChrome',
        ),
        isEmpty,
      );
      expect(
        f.dispatches.where((command) => command['action'] == 'focus'),
        isEmpty,
      );
      expect(events.where((event) => event['type'] == 'key'), isEmpty);
      f.reader.controls.finishAppearanceMenu(owner!);
      await f.event('key', {'key': 'F9'});
      await waitForReader(() => events.any((event) => event['type'] == 'key'));
      expect(events.where((event) => event['type'] == 'key'), hasLength(1));
    } finally {
      await subscription.cancel();
      await f.dispose();
    }
  });
}
