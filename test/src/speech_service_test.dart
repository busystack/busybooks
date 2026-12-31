import 'dart:async';

import 'package:busybooks/src/core/operation_failure.dart';
import 'package:busybooks/src/platform/speech_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/busybooks/speech');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> notify(Object? value) {
    final result = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('event', value)),
      (_) => result.complete(),
    );
    return result.future;
  }

  test(
    'speech channel preserves utterance identity, System and terminal reason',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'voices' ? ['Voice A', '', 'Voice A'] : null;
      });
      final service = SpeechService(channel: channel);
      addTearDown(service.dispose);
      final received = service.events.toList();
      expect(await service.voices(), [(id: 'Voice A', label: 'Voice A')]);
      await service.speak(
        utterance: 12,
        text: 'A quiet library',
        voice: '',
        speed: 1,
      );
      expect(calls.last.arguments, {
        'utterance': 12,
        'text': 'A quiet library',
        'voice': '',
        'speed': 1.0,
      });
      await service.pause();
      await service.resume();
      await notify('stopped');
      await notify({'utterance': 12, 'reason': 'unknown'});
      await notify({'utterance': '12', 'reason': 'completed'});
      await notify({'utterance': 12, 'reason': 'completed'});
      await notify({'utterance': 13, 'reason': 'cancelled'});
      await Future.wait([service.dispose(), service.dispose()]);
      expect(await received, [
        (utterance: 12, reason: SpeechEnd.completed),
        (utterance: 13, reason: SpeechEnd.cancelled),
      ]);
      expect(calls.map((c) => c.method), [
        'voices',
        'speak',
        'pause',
        'resume',
        'stop',
      ]);
    },
  );

  test(
    'Apple voice labels are independent of persistent identifiers',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => [
          {
            'id': 'voice.en-GB.1',
            'name': 'Samantha',
            'language': 'English (UK)',
          },
          {
            'id': 'voice.en-US.2',
            'name': 'Samantha',
            'language': 'English (US)',
          },
        ],
      );
      final service = SpeechService(channel: channel);
      addTearDown(service.dispose);
      expect(await service.voices(), [
        (id: 'voice.en-GB.1', label: 'Samantha · English (UK)'),
        (id: 'voice.en-US.2', label: 'Samantha · English (US)'),
      ]);
    },
  );

  test('voice enumeration and platform errors use speech failures', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'voices') return ['Voice A', 4];
      if (call.method == 'pause') {
        throw PlatformException(code: 'speech-failed');
      }
      return null;
    });
    final service = SpeechService(channel: channel);
    addTearDown(service.dispose);
    await expectLater(service.voices(), throwsA(isA<SpeechServiceFailure>()));
    await expectLater(
      service.pause(),
      throwsA(
        isA<SpeechServiceFailure>().having(
          FailureKind.classify,
          'recovery',
          FailureKind.speechUnavailable,
        ),
      ),
    );
  });
}
