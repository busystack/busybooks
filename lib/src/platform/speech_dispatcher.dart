import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

typedef _SpeechCallback = Void Function(Size, Size, Int32);

final class _ConnectionPrefix extends Struct {
  external Pointer<NativeFunction<_SpeechCallback>> begin;
  external Pointer<NativeFunction<_SpeechCallback>> end;
  external Pointer<NativeFunction<_SpeechCallback>> cancel;
  external Pointer<NativeFunction<_SpeechCallback>> pause;
  external Pointer<NativeFunction<_SpeechCallback>> resume;
  external Pointer<Void> index;
}

final class _Voice extends Struct {
  external Pointer<Utf8> name;
  external Pointer<Utf8> language;
  external Pointer<Utf8> variant;
}

typedef _Request = ({int id, String action, Map<String, Object> args});

/// Only the worker isolate touches Speech Dispatcher or its native callbacks.
Future<void> speechDispatcherWorker(SendPort reply) async {
  final commands = ReceivePort();
  _Dispatcher? dispatcher;
  try {
    dispatcher = _Dispatcher(reply);
    dispatcher.open();
    reply.send(commands.sendPort);
    await for (final _Request request in commands.cast<_Request>()) {
      try {
        final args = request.args;
        Object? result;
        switch (request.action) {
          case 'voices':
            result = dispatcher.voices();
          case 'speak':
            dispatcher.speak(
              args['utterance'] as int,
              args['text'] as String,
              args['voice'] as String,
              args['speed'] as double,
            );
          case 'pause':
            dispatcher.pause();
          case 'resume':
            dispatcher.resume();
          case 'stop':
            dispatcher.stop();
          case 'close':
            dispatcher.close();
          default:
            throw ArgumentError(request.action);
        }
        reply.send((request.id, true, result));
      } catch (error) {
        reply.send((request.id, false, error.toString()));
      }
      if (request.action == 'close') break;
    }
  } catch (error) {
    reply.send(error.toString());
  } finally {
    commands.close();
    dispatcher?.close();
  }
}

final class _Dispatcher {
  _Dispatcher(this.reply);
  final SendPort reply;
  final _lib = DynamicLibrary.open('libspeechd.so.2');
  Pointer<_ConnectionPrefix> _connection = nullptr;
  NativeCallable<_SpeechCallback>? _notifications;
  int? _message;
  int? _utterance;
  bool _namedVoice = false, _paused = false;

  void open() {
    const threaded = 1;
    final connect = _lib
        .lookupFunction<
          Pointer<_ConnectionPrefix> Function(
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            Int32,
          ),
          Pointer<_ConnectionPrefix> Function(
            Pointer<Utf8>,
            Pointer<Utf8>,
            Pointer<Utf8>,
            int,
          )
        >('spd_open');
    _connection = using(
      (arena) => connect(
        'busybooks'.toNativeUtf8(allocator: arena),
        'reader'.toNativeUtf8(allocator: arena),
        nullptr,
        threaded,
      ),
    );
    if (_connection == nullptr) {
      throw StateError(
        'Speech Dispatcher is unavailable. Install speech-dispatcher and an offline voice, then start the service.',
      );
    }
    final listener = _notifications = NativeCallable<_SpeechCallback>.listener(
      _onEvent,
    );
    _connection.ref.end = listener.nativeFunction;
    _connection.ref.cancel = listener.nativeFunction;
    const end = 2, cancel = 8;
    try {
      _setNumber('spd_set_notification_on', end | cancel);
    } catch (_) {
      close();
      rethrow;
    }
  }

  void _onEvent(int message, int client, int state) {
    const end = 1, cancel = 3;
    if (message != _message || (state != end && state != cancel)) return;
    final utterance = _utterance;
    _message = _utterance = null;
    reply.send({
      'utterance': utterance,
      'reason': state == end ? 'completed' : 'cancelled',
    });
  }

  void _check(int result) {
    if (result < 0) throw StateError('Speech Dispatcher rejected the request');
  }

  void _unary(String symbol) => _check(
    _lib.lookupFunction<
      Int32 Function(Pointer<Void>),
      int Function(Pointer<Void>)
    >(symbol)(_connection.cast()),
  );

  void _setNumber(String symbol, int value) => _check(
    _lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32),
      int Function(Pointer<Void>, int)
    >(symbol)(_connection.cast(), value),
  );

  List<String> voices() {
    if (_connection == nullptr) open();
    final list = _lib
        .lookupFunction<
          Pointer<Pointer<_Voice>> Function(Pointer<Void>),
          Pointer<Pointer<_Voice>> Function(Pointer<Void>)
        >('spd_list_synthesis_voices')(_connection.cast());
    if (list == nullptr) return const [];
    try {
      return [
        for (var i = 0; list[i] != nullptr; i++)
          if (list[i].ref.name != nullptr) list[i].ref.name.toDartString(),
      ];
    } finally {
      _lib.lookupFunction<
        Void Function(Pointer<Pointer<_Voice>>),
        void Function(Pointer<Pointer<_Voice>>)
      >('free_spd_voices')(list);
    }
  }

  void speak(int utterance, String text, String voice, double speed) {
    stop();
    // Synthesis voice is a connection setting. A fresh client restores
    // the user's configured default, including their language and module.
    if (_namedVoice && voice.isEmpty) close();
    if (_connection == nullptr) open();
    using((arena) {
      if (voice.isNotEmpty) {
        _check(
          _lib.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Utf8>),
            int Function(Pointer<Void>, Pointer<Utf8>)
          >('spd_set_synthesis_voice')(
            _connection.cast(),
            voice.toNativeUtf8(allocator: arena),
          ),
        );
        _namedVoice = true;
      }
      _setNumber(
        'spd_set_voice_rate',
        ((speed - 1) * 100).round().clamp(-100, 100),
      );
      const textPriority = 3;
      final message =
          _lib.lookupFunction<
            Int32 Function(Pointer<Void>, Int32, Pointer<Utf8>),
            int Function(Pointer<Void>, int, Pointer<Utf8>)
          >('spd_say')(
            _connection.cast(),
            textPriority,
            text.toNativeUtf8(allocator: arena),
          );
      _check(message);
      _message = message;
      _utterance = utterance;
    });
  }

  void pause() {
    if (_message == null || _paused) return;
    _unary('spd_pause');
    _paused = true;
  }

  void resume() {
    if (!_paused) return;
    _unary('spd_resume');
    _paused = false;
  }

  void stop() {
    if (_connection == nullptr) return;
    if (_message != null) {
      _unary('spd_cancel');
      _message = _utterance = null;
    }
    resume();
  }

  void close() {
    if (_connection == nullptr) return;
    try {
      stop();
    } finally {
      _lib.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('spd_close')(_connection.cast());
      _connection = nullptr;
      _notifications?.close();
      _notifications = null;
      _namedVoice = _paused = false;
      _message = _utterance = null;
    }
  }
}
