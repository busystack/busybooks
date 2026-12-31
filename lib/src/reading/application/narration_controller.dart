import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../platform/speech_service.dart';

abstract interface class NarrationSource {
  Stream<Map<String, dynamic>> get passageEvents;
  Future<void> requestPassage(int revision, {required bool advance});
  bool get canSpeakNext;
  Future<void> showSpeakingAnchor(Object? anchor);
}

enum NarrationStatus { stopped, loading, playing, paused }

class NarrationState {
  const NarrationState({
    this.status = NarrationStatus.stopped,
    this.text = '',
    this.error,
  });

  final NarrationStatus status;
  final String text;
  final String? error;
  bool get active => status != NarrationStatus.stopped;
  bool get paused => status == NarrationStatus.paused;
  bool get loading => status == NarrationStatus.loading;

  NarrationState withStatus(NarrationStatus value) =>
      NarrationState(status: value, text: text);
}

/// Owns speech independently of transient UI and stops it before a book changes.
class NarrationController extends Notifier<NarrationState> {
  NarrationController(this._reader);
  final NarrationSource Function(Ref) _reader;
  SpeechService get _speech => ref.read(speechServiceProvider);
  Completer<Map<String, dynamic>?>? _pendingPassage;
  int _revision = 0;
  int? _utterance;
  String _voice = '';
  bool _continuous = false, _changingPause = false, _restartOnResume = false;
  Map<String, dynamic>? _passage;

  @override
  NarrationState build() {
    final subscription = _speech.events.listen(_ended);
    ref.onDispose(() {
      ++_revision;
      _cancelPassage();
      unawaited(subscription.cancel());
    });
    return const NarrationState();
  }

  void _ended(SpeechEvent event) {
    if (event.utterance == 0) {
      if (state.active) unawaited(stop());
      return;
    }
    if (event.utterance != _utterance) return;
    _utterance = null;
    if (event.reason == SpeechEnd.completed &&
        _continuous &&
        !state.paused &&
        _reader(ref).canSpeakNext) {
      unawaited(_play(advance: true));
    } else {
      unawaited(stop());
    }
  }

  void _cancelPassage() {
    final pending = _pendingPassage;
    if (pending != null && !pending.isCompleted) pending.complete(null);
  }

  Future<Map<String, dynamic>?> _requestPassage(
    NarrationSource reader,
    int revision, {
    required bool advance,
  }) async {
    final timeout = Duration(seconds: advance ? 15 : 5);
    final reply = _pendingPassage = Completer<Map<String, dynamic>?>();
    final subscription = reader.passageEvents.listen((event) {
      if (!reply.isCompleted && event['request'] == revision) {
        reply.complete(event);
      }
    });
    try {
      // Listen before dispatch so an immediate reply cannot be missed.
      unawaited(
        reader.requestPassage(revision, advance: advance).catchError((
          Object error,
          StackTrace stack,
        ) {
          if (!reply.isCompleted) reply.completeError(error, stack);
        }),
      );
      return await reply.future.timeout(timeout);
    } finally {
      if (identical(_pendingPassage, reply)) _pendingPassage = null;
      await subscription.cancel();
    }
  }

  Future<void> start({
    Map<String, dynamic>? passage,
    bool continueReading = false,
  }) => _play(passage: passage, continueReading: continueReading);

  Future<void> _play({
    Map<String, dynamic>? passage,
    bool continueReading = false,
    bool advance = false,
  }) async {
    final revision = ++_revision;
    _cancelPassage();
    final reader = _reader(ref);
    final replacing = _utterance != null;
    _utterance = null;
    _changingPause = _restartOnResume = false;
    state = state.withStatus(NarrationStatus.loading);
    try {
      if (replacing) {
        await _speech.stop();
        if (revision != _revision) return;
      }
      if (passage == null) {
        passage = await _requestPassage(reader, revision, advance: advance);
        if (passage == null || revision != _revision) return;
        continueReading = passage['selected'] != true;
      }
      if (passage['message'] case final String message) {
        throw SpeechServiceFailure(message);
      }
      final text = passage['text']?.toString() ?? '';
      if (text.trim().isEmpty) {
        await _finish(error: advance ? null : 'no-text');
        return;
      }
      final settings = ref.read(appSettingsControllerProvider).data;
      final preferred = settings['voice'] as String;
      // An automatic continuation uses the voice already resolved for the
      // preceding passage. System speech never needs the installed catalog.
      if (!advance) {
        final available =
            preferred.isEmpty ||
            (await availableVoices()).any((voice) => voice.id == preferred);
        if (revision != _revision) return;
        _voice = available ? preferred : '';
      }
      _passage = passage;
      _continuous = continueReading;
      // Set ownership before calling native code. Even a very short utterance
      // can finish before the method reply crosses the platform channel.
      _utterance = revision;
      await _speech.speak(
        utterance: revision,
        text: text,
        voice: _voice,
        speed: settings['speed'] as num,
      );
      if (revision != _revision) return;
      state = NarrationState(status: NarrationStatus.playing, text: text);
      await reader.showSpeakingAnchor(passage['anchor']);
    } catch (error) {
      if (revision == _revision) await _finish(error: error.toString());
    }
  }

  Future<void> pauseResume() async {
    final revision = _utterance;
    if (revision == null || state.loading || _changingPause) return;
    if (state.paused && _restartOnResume) {
      return start(passage: _passage, continueReading: _continuous);
    }
    _changingPause = true;
    final paused = state.paused;
    try {
      await (paused ? _speech.resume() : _speech.pause());
      if (revision != _revision) return;
      state = state.withStatus(
        paused ? NarrationStatus.playing : NarrationStatus.paused,
      );
    } catch (error) {
      if (revision == _revision) await _finish(error: error.toString());
    } finally {
      if (revision == _revision) _changingPause = false;
    }
  }

  Future<void> stop() => _finish();

  Future<void> _finish({String? error}) async {
    final revision = ++_revision;
    _cancelPassage();
    final stopNative = _utterance != null, clearAnchor = _passage != null;
    _utterance = null;
    _passage = null;
    _continuous = _changingPause = _restartOnResume = false;
    state = NarrationState(error: error);
    try {
      if (stopNative) await _speech.stop();
    } on SpeechServiceFailure catch (failure) {
      if (revision == _revision) {
        state = NarrationState(error: error ?? failure.message);
      }
      debugPrint('Read Aloud could not stop its speech service: $failure');
    } finally {
      if (clearAnchor && revision == _revision) {
        await _reader(ref).showSpeakingAnchor(null);
      }
    }
  }

  Future<void> configure({String? voice, num? speed}) async {
    final revision = _revision;
    await ref.read(appSettingsControllerProvider.notifier).update({
      if (voice != null) 'voice': voice,
      if (speed != null) 'speed': speed,
    });
    if (revision != _revision || _utterance == null || _passage == null) return;
    // Starting audio and immediately pausing can leak the first syllable.
    if (state.paused) {
      _restartOnResume = true;
      return;
    }
    await start(passage: _passage, continueReading: _continuous);
  }

  Future<List<SpeechVoice>> availableVoices() => _speech.voices();
}
