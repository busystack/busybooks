import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/operation_failure.dart';
import 'speech_dispatcher.dart';

final class SpeechServiceFailure implements Exception, ClassifiedFailure {
  const SpeechServiceFailure(this.message);
  final String message;
  @override
  FailureKind get kind => FailureKind.speechUnavailable;
  @override
  String toString() => message;
}

enum SpeechEnd { completed, cancelled }

typedef SpeechVoice = ({String id, String label});

typedef SpeechEvent = ({int utterance, SpeechEnd reason});

abstract interface class SpeechService {
  factory SpeechService({MethodChannel? channel}) = _PlatformSpeechService;

  Stream<SpeechEvent> get events;
  Future<List<SpeechVoice>> voices();
  Future<void> speak({
    required int utterance,
    required String text,
    required String voice,
    required num speed,
  });
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> dispose();
}

final speechServiceProvider = Provider<SpeechService>((ref) {
  final service = SpeechService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

final class _PlatformSpeechService implements SpeechService {
  _PlatformSpeechService({MethodChannel? channel})
    : _channel =
          channel ??
          (Platform.isWindows || Platform.isIOS
              ? const MethodChannel('io.busystack.busybooks/speech')
              : null) {
    _channel?.setMethodCallHandler((call) async {
      if (call.method == 'event') _onEvent(call.arguments);
    });
  }

  final MethodChannel? _channel;
  final _events = StreamController<SpeechEvent>.broadcast();
  @override
  Stream<SpeechEvent> get events => _events.stream;

  void _onEvent(Object? value) {
    if (_disposal != null) return;
    if (value case {'utterance': final int id, 'reason': final String name}) {
      final reason = SpeechEnd.values.where((e) => e.name == name).firstOrNull;
      if (reason != null &&
          (id > 0 || id == 0 && reason == SpeechEnd.cancelled)) {
        _events.add((utterance: id, reason: reason));
      }
    }
  }

  @override
  Future<List<SpeechVoice>> voices() async {
    final value = await _request('voices');
    if (value is! List) {
      throw const SpeechServiceFailure('Invalid speech voice list');
    }
    final voices = <String, SpeechVoice>{};
    for (final item in value) {
      final SpeechVoice voice = switch (item) {
        final String name => (id: name, label: name),
        {
          'id': final String id,
          'name': final String name,
          'language': final String language,
        } =>
          (id: id, label: '$name · $language'),
        _ => throw const SpeechServiceFailure('Invalid speech voice list'),
      };
      if (voice.id.isNotEmpty) voices.putIfAbsent(voice.id, () => voice);
    }
    return List.unmodifiable(voices.values);
  }

  @override
  Future<void> speak({
    required int utterance,
    required String text,
    required String voice,
    required num speed,
  }) async {
    await _request('speak', {
      'utterance': utterance,
      'text': text,
      'voice': voice,
      'speed': speed.toDouble(),
    });
  }

  @override
  Future<void> pause() async => await _request('pause');
  @override
  Future<void> resume() async => await _request('resume');
  @override
  Future<void> stop() async => await _request('stop');

  Future<void>? _disposal;
  bool _channelUsed = false;
  Future<SendPort>? _starting;
  SendPort? _port;
  Isolate? _isolate;
  ReceivePort? _replies;
  int _serial = 0;
  final _pending = <int, Completer<Object?>>{};
  static const _closed = SpeechServiceFailure('Speech service is closed');

  Future<Object?> _request(
    String action, [
    Map<String, Object> args = const {},
  ]) async {
    if (_disposal != null) throw _closed;
    if (_channel case final channel?) {
      _channelUsed = true;
      return _invoke(channel, action, args);
    }
    if (_port == null) {
      _starting ??= _start().whenComplete(() => _starting = null);
      await _starting;
    }
    if (_disposal != null) throw _closed;
    return _send(action, args);
  }

  Future<Object?> _invoke(
    MethodChannel channel,
    String action,
    Map<String, Object> args,
  ) async {
    try {
      return await channel.invokeMethod<Object>(action, args);
    } on PlatformException catch (error) {
      throw SpeechServiceFailure(error.message ?? error.code);
    } on MissingPluginException catch (error) {
      throw SpeechServiceFailure(
        error.message ?? 'Speech service is unavailable',
      );
    }
  }

  Future<Object?> _send(String action, [Map<String, Object> args = const {}]) {
    final port = _port;
    if (port == null) throw const SpeechServiceFailure('Speech worker stopped');
    final id = ++_serial, reply = Completer<Object?>();
    _pending[id] = reply;
    port.send((id: id, action: action, args: args));
    return reply.future;
  }

  Future<SendPort> _start() async {
    final replies = _replies = ReceivePort();
    final ready = Completer<SendPort>();
    try {
      _isolate = await Isolate.spawn(
        speechDispatcherWorker,
        replies.sendPort,
        onExit: replies.sendPort,
        onError: replies.sendPort,
      );
      replies.listen((Object? message) {
        switch (message) {
          case SendPort port:
            _port = port;
            ready.complete(port);
          case (int id, bool success, final value):
            final pending = _pending.remove(id);
            if (success) {
              pending?.complete(value);
            } else {
              pending?.completeError(SpeechServiceFailure(value.toString()));
            }
          case Map():
            _onEvent(message);
          default:
            final failure = SpeechServiceFailure(
              message is String ? message : 'Speech worker stopped',
            );
            if (!ready.isCompleted) ready.completeError(failure);
            _disconnect(failure);
        }
      });
      return await ready.future;
    } catch (_) {
      _disconnect(_closed);
      rethrow;
    }
  }

  void _disconnect(SpeechServiceFailure failure) {
    _port = null;
    _isolate?.kill();
    _isolate = null;
    _replies?.close();
    _replies = null;
    for (final pending in _pending.values) {
      pending.completeError(failure);
    }
    _pending.clear();
  }

  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    try {
      await _starting;
      if (_channel case final channel? when _channelUsed) {
        await _invoke(channel, 'stop', const {});
      }
      if (_port != null) await _send('close');
    } on SpeechServiceFailure catch (error) {
      debugPrint('Speech shutdown failed: $error');
    } finally {
      _channel?.setMethodCallHandler(null);
      _disconnect(_closed);
      await _events.close();
    }
  }
}
