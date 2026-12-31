import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../app/busybooks_design.dart';
import '../../app/localization.dart';
import '../../app/product_actions.dart';
import '../../platform/speech_service.dart';
import '../application/reader_controller.dart';

sealed class _SpeechOption {}

final class _Voice extends _SpeechOption {
  _Voice(this.name);
  final String name;
}

final class _Speed extends _SpeechOption {
  _Speed(this.value);
  final num value;
}

final class _VoiceRange extends _SpeechOption {
  _VoiceRange(this.voices);
  final List<SpeechVoice> voices;
}

// eSpeak can expose thousands of variants. Each range opens a fresh native
// menu so the host never has to build the entire catalog in one request.
const _voicePageSize = 128;

List<BusyBooksPopupMenuItem<_SpeechOption>> _voiceItems(
  List<SpeechVoice> voices,
  String selected,
) {
  if (voices.length > _voicePageSize) {
    final size = math.max(
      _voicePageSize,
      (voices.length / _voicePageSize).ceil(),
    );
    return [
      for (final group in voices.slices(size))
        BusyBooksPopupMenuItem(
          value: _VoiceRange(group),
          label: '${group.first.label} … ${group.last.label}',
          checked: group.any((voice) => voice.id == selected),
          trailingCheck: true,
        ),
    ];
  }
  return [
    for (final voice in voices)
      BusyBooksPopupMenuItem(
        value: _Voice(voice.id),
        label: voice.label,
        checked: voice.id == selected,
        trailingCheck: true,
      ),
  ];
}

Future<void> showSpeechOptionsMenu(BuildContext context, WidgetRef ref) =>
    runAppAction(context, () async {
      final reader = ref.read(readerControllerProvider.notifier);
      final speech = ref.read(narrationControllerProvider.notifier);
      var menu = BusyBooksMenuSession();
      final previousFocus = FocusManager.instance.primaryFocus;
      final owner = await reader.controls.prepareAppearanceMenu(
        dismiss: () => menu.dismiss(),
      );
      if (owner == null) return;
      try {
        final voices = await speech.availableVoices();
        if (!context.mounted || !reader.controls.ownsAppearanceMenu(owner)) {
          return;
        }
        final settings = ref.read(appSettingsControllerProvider).data;
        final l = context.l10n;
        final voice = voices.any((voice) => voice.id == settings['voice'])
            ? settings['voice']
            : '';
        final speed = settings['speed'] as num;
        final catalog = voices.length > _voicePageSize
            ? voices.sortedBy((v) => v.label.toLowerCase())
            : voices;
        var choice = await showBusyBooksMenu<_SpeechOption>(
          context: context,
          session: menu,
          focusFirst: true,
          preferAbove: true,
          items: [
            BusyBooksSubmenuItem(
              label: l.voice,
              items: [
                BusyBooksPopupMenuItem(
                  value: _Voice(''),
                  label: l.system,
                  checked: voice == '',
                  trailingCheck: true,
                ),
                ..._voiceItems(catalog, voice),
              ],
            ),
            BusyBooksSubmenuItem(
              label: l.speed,
              items: [
                for (final value in ({
                  .5,
                  .75,
                  1,
                  1.25,
                  1.5,
                  1.75,
                  2,
                  speed,
                }.toList()..sort()))
                  BusyBooksPopupMenuItem(
                    value: _Speed(value),
                    label: '$value×',
                    checked: speed == value,
                    trailingCheck: true,
                  ),
              ],
            ),
          ],
        );
        while (true) {
          if (!context.mounted || !reader.controls.ownsAppearanceMenu(owner)) {
            return;
          }
          switch (choice) {
            case _VoiceRange(:final voices):
              menu = BusyBooksMenuSession();
              choice = await showBusyBooksMenu<_SpeechOption>(
                context: context,
                session: menu,
                focusFirst: true,
                preferAbove: true,
                items: _voiceItems(voices, voice),
              );
            case _Voice(:final name):
              return await speech.configure(voice: name);
            case _Speed(:final value):
              return await speech.configure(speed: value);
            case null:
              return;
          }
        }
      } finally {
        final current = reader.controls.ownsAppearanceMenu(owner);
        reader.controls.finishAppearanceMenu(owner);
        if (current && previousFocus?.context?.mounted == true) {
          previousFocus!.requestFocus();
        }
      }
    });
