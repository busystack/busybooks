import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../domain/reader_bridge.dart';

const readerChannel = MethodChannel('io.busystack.busybooks/reader');

/// Serializes inbound events and protects outbound multi-frame transfers.
/// Acknowledgements must bypass the event queue, since the current handler
/// may itself be waiting for a renderer reply.
final class ReaderTransport {
  ReaderTransport({required this.session, this.channel = readerChannel});
  final MethodChannel channel;
  final String Function() session;
  Future<void> _eventTail = Future.value();
  Future<void>? _commandTail;
  final _bridgeAssembler = ReaderBridgeAssembler();
  int _bridgeRevision = 0;
  int _flushRequest = 0;
  Completer<void>? _ack;
  Future<void>? _draining;
  Object? _deliveryFailure;

  Future<void> get settled => _eventTail;

  /// A flush must observe every location delivered before its acknowledgement.
  /// Unlike layout replies, flush replies therefore use the ordinary event queue.
  Future<void> flush(Future<void> Function(int request) send) {
    final pending = _draining;
    if (pending != null) return pending;
    final ack = _ack = Completer<void>();
    final request = ++_flushRequest;
    return _draining =
        Future.wait<void>(
          [ack.future, Future.sync(() => send(request))],
          eagerError: true,
        ).timeout(const Duration(seconds: 5)).then<void>((_) {}).whenComplete(
          () {
            _draining = null;
            _ack = null;
          },
        );
  }

  void deliveryFailed(Object error) {
    _deliveryFailure = error;
    if (_ack?.isCompleted == false) _ack!.completeError(error);
  }

  void clearDeliveryFailure() => _deliveryFailure = null;

  void flushed(Object? request) {
    final ack = _ack;
    if (request != _flushRequest || ack == null || ack.isCompleted) return;
    if (_deliveryFailure case final error?) {
      ack.completeError(error);
    } else {
      ack.complete();
    }
  }

  Future<void> enqueue(Future<void> Function() operation) {
    final result = _eventTail.then((_) => operation());
    _eventTail = result.catchError((Object _) {});
    return result;
  }

  void listen({
    required bool Function(Map<String, dynamic>) acknowledge,
    required Future<void> Function(Map<String, dynamic>) receive,
    required void Function(Object) onWarning,
    void Function(String)? onShortcut,
  }) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'readerShortcut') {
        if (call.arguments case {
          'session': final String owner,
          'key': final String key,
        }) {
          if (owner == session() && (key == 'r' || key == 'f')) {
            onShortcut?.call(key);
          }
        }
        return;
      }
      if (call.method == 'event' && call.arguments is String) {
        final text = call.arguments as String;
        if (text.length > readerBridgeFrameBytes ||
            utf8.encode(text).length > readerBridgeFrameBytes) {
          throw PlatformException(code: 'reader-bridge-size');
        }
        var msg = (jsonDecode(text) as Map).cast<String, dynamic>();
        if (msg['session'] != session()) return;
        try {
          final assembled = _bridgeAssembler.accept(msg);
          if (assembled == null) return;
          msg = assembled;
        } catch (error) {
          msg = {
            'type': 'bridgeError',
            'session': session(),
            'message': error.toString(),
          };
        }

        if (acknowledge(msg)) return;
        await enqueue(() async {
          if (msg['session'] != session()) return;
          try {
            await receive(msg);
          } catch (error) {
            if (msg['session'] == session()) onWarning(error);
            rethrow;
          }
        });
      }
    });
  }

  void dispose() => channel.setMethodCallHandler(null);

  Future<void> dispatch(
    String action,
    Map<String, dynamic> args, {
    required bool Function() current,
    Future<bool> Function()? validate,
    void Function()? beforeDispatch,
  }) {
    final frames = readerBridgeFrames(
      {'action': action, ...args, 'session': session()},
      ++_bridgeRevision,
      command: true,
    ).toList();

    Future<void> deliver() async {
      if (!current()) return;
      if (validate != null && !await validate()) return;
      if (!current()) return;
      beforeDispatch?.call();
      for (final frame in frames) {
        if (!current()) return;
        await channel.invokeMethod<void>('dispatch', jsonEncode(frame));
      }
    }

    // Preserve immediate submission when the channel is free. A queued
    // command is allowed to run even if its predecessor failed.
    final previous = _commandTail;
    if (frames.length == 1 && previous == null) return deliver();
    final operation = previous == null
        ? deliver()
        : previous.catchError((Object _) {}).then((_) => deliver());
    _commandTail = operation;
    void finished() {
      if (identical(_commandTail, operation)) _commandTail = null;
    }

    unawaited(
      operation.then(
        (_) => finished(),
        onError: (Object _, StackTrace _) => finished(),
      ),
    );
    return operation;
  }
}
