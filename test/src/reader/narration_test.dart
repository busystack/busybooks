import 'dart:async';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/platform/speech_service.dart';
import 'package:busybooks/src/reading/application/narration_controller.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

void main() {
  group('utterance ownership', () {
    late FixtureSpeech speech;
    late ReaderFixture f;
    late NarrationController narration;
    const passage = {
      'text': 'First passage',
      'anchor': {'page': 0},
    };
    const replacement = {
      'text': 'Replacement',
      'anchor': {'page': 1},
    };
    NarrationState current() => f.container.read(narrationControllerProvider);

    setUp(() async {
      speech = FixtureSpeech();
      f = await ReaderFixture.create('text.pdf', speech: speech);
      narration = f.container.read(narrationControllerProvider.notifier);
      await f.event('navigation', {'next': true});
    });

    tearDown(() async {
      await f.dispose();
      await speech.dispose();
    });

    test(
      'cancellation and duplicate terminal events never advance a book',
      () async {
        await narration.start(passage: passage, continueReading: true);
        speech.finish(reason: SpeechEnd.cancelled);
        speech.finish();
        await waitForReader(() => !current().active);
        expect(
          f.dispatches.where((m) => m['action'] == 'advanceSpeech'),
          isEmpty,
        );
        expect(f.dispatches.last['anchor'], isNull);
        expect(speech.calls.map((c) => c.action), ['speak']);
      },
    );

    test('a superseded speak reply cannot stop the new passage', () async {
      final pending = speech.speakReply = Completer<void>();
      final first = narration.start(passage: passage);
      await waitForReader(() => speech.calls.any((c) => c.action == 'speak'));
      final old = speech.current;
      speech.speakReply = null;
      await narration.start(passage: replacement, continueReading: true);
      speech.finish(utterance: old);
      pending.complete();
      await first;
      expect(current().status, NarrationStatus.playing);
      expect(current().text, replacement['text']);
      expect(speech.calls.map((c) => c.action), ['speak', 'stop', 'speak']);
      expect(f.dispatches.last['anchor'], replacement['anchor']);
    });

    test(
      'an early completion cannot be resurrected by the speak reply',
      () async {
        final pending = speech.speakReply = Completer<void>();
        final starting = narration.start(passage: passage);
        await waitForReader(() => speech.calls.any((c) => c.action == 'speak'));
        speech.finish();
        await waitForReader(() => !current().active);
        pending.complete();
        await starting;
        expect(current().active, isFalse);
        expect(f.dispatches.last['anchor'], isNull);
      },
    );

    test(
      'pause is single-flight and cannot resurrect stopped speech',
      () async {
        await narration.start(passage: passage);
        final pending = speech.pauseReply = Completer<void>();
        final pause = narration.pauseResume();
        await narration.pauseResume();
        await narration.stop();
        pending.complete();
        await pause;
        expect(current().active, isFalse);
        expect(speech.calls.map((c) => c.action), ['speak', 'pause', 'stop']);
      },
    );

    test(
      'a delayed stop cannot clear a new passage or its highlight',
      () async {
        await narration.start(passage: passage);
        final pending = speech.stopReply = Completer<void>();
        final stop = narration.stop();
        await narration.start(passage: replacement);
        pending.complete();
        await stop;
        expect(current().text, replacement['text']);
        expect(f.dispatches.last['anchor'], replacement['anchor']);
      },
    );

    test(
      'empty replacement stops old audio and clears its highlight',
      () async {
        await narration.start(passage: passage);
        await narration.start(passage: {'text': ' '});
        expect(current().error, 'no-text');
        expect(speech.calls.map((c) => c.action), ['speak', 'stop']);
        expect(f.dispatches.last['anchor'], isNull);
      },
    );

    test(
      'named, missing and system voice choices resolve independently',
      () async {
        await narration.start(passage: passage);
        await narration.configure(voice: 'Fixture Voice 2');
        await narration.configure(voice: 'Removed Voice');
        await narration.configure(voice: 'Fixture Voice');
        await narration.configure(voice: '');
        expect(
          speech.calls
              .where((call) => call.action == 'speak')
              .map((call) => call.args['voice']),
          ['', 'Fixture Voice 2', '', 'Fixture Voice', ''],
        );
      },
    );
  });

  test('narration retains its passage and paused state when voice/speed change, then stops when the reader closes', () async {
    final speech = FixtureSpeech(),
        f = await ReaderFixture.create('reflowable.epub', speech: speech);
    try {
      final narration = f.container.read(narrationControllerProvider.notifier);
      const passage = {
        'text': 'A quiet library',
        'anchor': {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0},
      };
      await narration.start(passage: passage);
      expect(
        f.container.read(narrationControllerProvider).status,
        NarrationStatus.playing,
      );
      expect(f.dispatches.last['anchor'], passage['anchor']);
      await narration.pauseResume();
      expect(
        f.container.read(narrationControllerProvider).status,
        NarrationStatus.paused,
      );
      await narration.configure(voice: 'Fixture Voice 2', speed: 1.5);
      expect(
        f.container.read(narrationControllerProvider).status,
        NarrationStatus.paused,
      );
      expect(
        speech.calls.where((call) => call.action == 'speak'),
        hasLength(1),
      );
      await narration.pauseResume();
      final spoken = speech.calls.lastWhere((c) => c.action == 'speak');
      expect(spoken.args['text'], passage['text']);
      expect(spoken.args['voice'], 'Fixture Voice 2');
      expect(spoken.args['speed'], 1.5);
      expect(
        f.container.read(narrationControllerProvider).status,
        NarrationStatus.playing,
      );
      await f.reader.close();
      expect(speech.calls.last.action, 'stop');
      expect(f.container.read(narrationControllerProvider).active, isFalse);
      final stopped = f.dispatches.lastIndexWhere(
        (m) => m['action'] == 'speaking' && m['anchor'] == null,
      );
      expect(stopped, greaterThanOrEqualTo(0));
      expect(
        stopped,
        lessThan(f.dispatches.lastIndexWhere((m) => m['action'] == 'flush')),
      );
    } finally {
      await f.dispose();
      await speech.dispose();
    }
  });
  test('read-aloud from position continues in order, stops at the end and does not turn a selection into continuous narration', () async {
    final speech = FixtureSpeech(),
        f = await ReaderFixture.create('text.pdf', speech: speech);
    try {
      f.onDispatch = (message) async {
        if (message['action'] == 'passage' ||
            message['action'] == 'advanceSpeech') {
          final advanced = message['action'] == 'advanceSpeech';
          if (advanced) await f.event('navigation', {'next': false});
          await f.event('passage', {
            'request': message['request'],
            'text': advanced ? 'Second passage' : 'First passage',
            'selected': false,
            'anchor': {'page': advanced ? 1 : 0},
          });
        }
      };
      await f.event('navigation', {'next': true});
      final narration = f.container.read(narrationControllerProvider.notifier);
      await narration.start();
      speech.finish();
      final elapsed = Stopwatch()..start();
      while (f.container.read(narrationControllerProvider).text !=
              'Second passage' ||
          f.container.read(narrationControllerProvider).status !=
              NarrationStatus.playing) {
        if (elapsed.elapsed > const Duration(seconds: 5)) {
          fail('Continuation did not reach the next passage');
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      speech.finish();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(f.container.read(narrationControllerProvider).active, isFalse);
      expect(
        speech.calls
            .where((c) => c.action == 'speak')
            .map((c) => c.args['text']),
        ['First passage', 'Second passage'],
      );
      await f.event('navigation', {'next': true});
      await narration.start(
        passage: {
          'text': 'Selected sentence',
          'anchor': {'page': 1},
        },
      );
      speech.finish();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(speech.calls.where((c) => c.action == 'speak').length, 3);
      expect(f.container.read(narrationControllerProvider).active, isFalse);
    } finally {
      await f.dispose();
      await speech.dispose();
    }
  });
  test('closing an inactive speech error clears it without starting language resources', () async {
    final speech = FixtureSpeech(),
        f = await ReaderFixture.create('text.pdf', speech: speech);
    try {
      final narration = f.container.read(narrationControllerProvider.notifier);
      await narration.start(
        passage: {
          'text': '',
          'anchor': {'page': 0},
        },
      );
      expect(f.container.read(narrationControllerProvider).error, 'no-text');
      await narration.stop();
      expect(f.container.read(narrationControllerProvider).error, isNull);
      expect(speech.calls, isEmpty);
    } finally {
      await f.dispose();
      await speech.dispose();
    }
  });

  test(
    'disposed speech service rejects calls without restarting its worker',
    () async {
      final speech = SpeechService();
      await speech.dispose();
      await expectLater(speech.events, emitsDone);
      await expectLater(speech.voices(), throwsA(isA<SpeechServiceFailure>()));
      await speech.dispose();
    },
  );

  for (final programmingFailure in [false, true]) {
    test(
      'speech stop ${programmingFailure ? 'propagates programming errors' : 'reports service loss without trapping safe navigation'}',
      () async {
        final speech = FixtureSpeech();
        final f = await ReaderFixture.create('text.pdf', speech: speech);
        try {
          final narration = f.container.read(
            narrationControllerProvider.notifier,
          );
          await narration.start(
            passage: {
              'text': 'A quiet library',
              'anchor': {'page': 0},
            },
          );
          speech.stopError = programmingFailure
              ? ArgumentError('unexpected stop contract')
              : const SpeechServiceFailure(
                  'injected speech service unavailable',
                );
          if (programmingFailure) {
            await expectLater(narration.stop(), throwsArgumentError);
          } else {
            await narration.stop();
            expect(
              f.container.read(narrationControllerProvider).error,
              'injected speech service unavailable',
            );
          }
          expect(f.container.read(narrationControllerProvider).active, isFalse);
          await f.reader.suspend();
          expect(f.reader.suspended, isTrue);
          await f.reader.close();
          expect(f.state.bookId, isNull);
        } finally {
          speech.stopError = null;
          await f.dispose();
          await speech.dispose();
        }
      },
    );
  }

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    testWidgets(
      'speech options use native checked submenus on $platform and retain settings',
      (tester) async {
        final speech = FixtureSpeech();
        late ReaderFixture f;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            speech: speech,
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          );
          await f.container.read(appSettingsControllerProvider.notifier).update(
            {'speed': 1.1},
          );
          await f.container
              .read(narrationControllerProvider.notifier)
              .start(
                passage: {
                  'text': 'Speech sample',
                  'anchor': {'page': 0},
                },
              );
        });
        Map? payload;
        String selection = 'Fixture Voice 2';
        try {
          await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
          debugDefaultTargetPlatformOverride = platform;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel(nativeMenuChannelName),
                (call) async {
                  if (call.method != 'show') return true;
                  payload = call.arguments as Map;
                  return nativeLeaves(payload!['entries'] as List)
                      .indexWhere((e) => e['label'] == selection);
                },
              );
          await tester.tap(find.byTooltip('Voice and Speed'));
          await pumpUntilWorker(
            tester,
            () =>
                f.container.read(appSettingsControllerProvider).data['voice'] ==
                'Fixture Voice 2',
          );
          expect((payload!['entries'] as List).map((e) => e['label']), [
            'Voice',
            'Speed',
          ]);
          expect(
            nativeLeaves(payload!['entries'] as List)
                .singleWhere((e) => e['label'] == '1.1×')['selected'],
            isTrue,
          );
          expect(
            nativeLeaves(payload!['entries'] as List)
                .singleWhere((e) => e['label'] == 'System')['selected'],
            isTrue,
          );
          selection = '1.5×';
          await tester.tap(find.byTooltip('Voice and Speed'));
          await pumpUntilWorker(
            tester,
            () =>
                f.container.read(appSettingsControllerProvider).data['speed'] ==
                1.5,
          );
          expect(
            nativeLeaves(
              payload!['entries'] as List,
            ).singleWhere((e) => e['label'] == 'Fixture Voice 2')['selected'],
            isTrue,
          );
          expect(f.state.panel, isNull);
          expect(f.calls.where((c) => c.method == 'popover'), isEmpty);
          expect(speech.calls.where((e) => e.action == 'voices'), isNotEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }

  testWidgets(
    'large voice catalogs fit the native menu and retain late entries',
    (tester) async {
      final speech = FixtureSpeech();
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          speech: speech,
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        await f.container
            .read(narrationControllerProvider.notifier)
            .start(
              passage: {
                'text': 'Speech sample',
                'anchor': {'page': 0},
              },
            );
      });
      final names = List.generate(
        15000,
        (i) => 'Voice ${i.toString().padLeft(5, '0')}',
      );
      speech.voicesReply = Completer<List<String>>()..complete(names);
      var shows = 0;
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(nativeMenuChannelName),
              (call) async {
                if (call.method != 'show') return true;
                shows++;
                final rows = nativeLeaves(
                  (call.arguments as Map)['entries'] as List,
                );
                expect(rows.length, lessThan(150));
                return rows.indexWhere(
                  (row) => (row['label'] as String).endsWith(names.last),
                );
              },
            );
        await tester.tap(find.byTooltip('Voice and Speed'));
        await pumpUntilWorker(
          tester,
          () =>
              f.container.read(appSettingsControllerProvider).data['voice'] ==
              names.last,
        );
        expect(shows, 2);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  for (final pending in ['enumeration', 'choice']) {
    for (final transition in ['hidden', 'replacement']) {
      testWidgets('speech options reject late $pending after $transition', (
        tester,
      ) async {
        final speech = FixtureSpeech();
        late ReaderFixture f;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            speech: speech,
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          );
          await f.container
              .read(narrationControllerProvider.notifier)
              .start(
                passage: {
                  'text': 'Speech sample',
                  'anchor': {'page': 0},
                },
              );
        });
        final choice = Completer<int?>();
        List<Map>? rows;
        var shows = 0;
        try {
          await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
          final previousVoices = speech.calls
              .where((c) => c.action == 'voices')
              .length;
          if (pending == 'enumeration') {
            speech.voicesReply = Completer<List<String>>();
          }
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel(nativeMenuChannelName),
                (call) async {
                  if (call.method != 'show') return true;
                  shows++;
                  rows = nativeLeaves(
                    (call.arguments as Map)['entries'] as List,
                  );
                  return choice.future;
                },
              );
          await tester.tap(find.byTooltip('Voice and Speed'));
          await pumpUntilWorker(
            tester,
            () => pending == 'enumeration'
                ? speech.calls.where((c) => c.action == 'voices').length >
                      previousVoices
                : rows != null,
          );
          await runWorkerAction(tester, () async {
            if (transition == 'hidden') {
              await f.reader.show(false);
            } else {
              final next = await f.container
                  .read(workspaceControllerProvider.notifier)
                  .openPath(p.absolute('test/fixtures/mixed-pages.pdf'));
              f.container
                  .read(appRouterProvider)
                  .go('/read/${next.books.single.id}');
            }
          }, settle: false);
          if (transition == 'replacement') {
            await pumpUntilWorker(
              tester,
              () => f.calls.where((c) => c.method == 'open').length == 2,
              settle: false,
            );
            await runWorkerAction(tester, f.finishColdOpen);
          }
          final afterRetirement = f.calls.length;
          speech.voicesReply?.complete(['Late voice']);
          choice.complete(
            rows?.indexWhere((e) => e['label'] == 'Fixture Voice 2'),
          );
          await tester.pumpAndSettle();
          expect(shows, pending == 'enumeration' ? 0 : 1);
          expect(
            f.container.read(appSettingsControllerProvider).data['voice'],
            '',
          );
          expect(
            f.calls.skip(afterRetirement).where((c) => c.method == 'focus'),
            isEmpty,
          );
          expect(f.calls.where((c) => c.method == 'popover'), isEmpty);
        } finally {
          if (speech.voicesReply case final reply? when !reply.isCompleted) {
            reply.complete([]);
          }
          if (!choice.isCompleted) choice.complete();
          await disposeHeaderApplication(tester, f);
        }
      });
    }
  }
}
