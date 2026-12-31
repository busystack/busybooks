import 'dart:async';

import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/platform/speech_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/annotation_store_gate.dart';
import '../support/reader_fixture.dart';

void main() {
  test(
    'iPad reader closure stops an utterance and ignores late completion',
    () async {
      final speech = FixtureSpeech();
      final f = await ReaderFixture.create('text.pdf', speech: speech);
      addTearDown(f.dispose);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final narration = f.container.read(narrationControllerProvider.notifier);
      await narration.start(
        passage: {'text': 'Read on iPad'},
        continueReading: true,
      );
      final id = speech.current;
      await f.reader.close();
      expect(speech.calls.where((call) => call.action == 'stop'), hasLength(1));
      speech.finish(utterance: id, reason: SpeechEnd.completed);
      await Future<void>.delayed(Duration.zero);
      expect(f.container.read(narrationControllerProvider).active, isFalse);
      expect(
        speech.calls.where((call) => call.action == 'speak'),
        hasLength(1),
      );
    },
  );

  test(
    'temporary navigation preserves the stored sidebar across width changes',
    () async {
      final f = await ReaderFixture.create('text.pdf');
      addTearDown(f.dispose);
      final controller = f.sidebarController;
      await controller.setOpen(true);
      controller.toggle('volume');
      controller.scrolled('outline', 72);
      final expansion = f.sidebar.expanded;
      await controller.selectPanel(
        BookSidebarPanel.annotations,
        temporary: true,
      );
      expect(f.sidebar.temporaryOpen, isTrue);
      await controller.setOpen(false, temporary: true);
      expect(f.sidebar.visible(true), isFalse);
      expect(f.sidebar.visible(false), isTrue);
      expect(f.sidebar.expanded, expansion);
      expect(f.sidebar.scroll['outline'], 72);
      final data = f.container.read(appSettingsControllerProvider).data;
      expect(data['readerSidebar'], true);
      expect(data['readerPanel'], 'annotations');
      await controller.setOpen(false);
      await controller.setOpen(true, temporary: true);
      expect(f.sidebar.visible(false), isFalse);
      expect(
        f.container.read(appSettingsControllerProvider).data['readerSidebar'],
        false,
      );
    },
  );

  test('reselecting the exact passage recolors one persisted iPad mark and keeps its note', () async {
    final f = await ReaderFixture.create('text.pdf');
    addTearDown(f.dispose);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await f.openSelectionNote();
      await f.reader.highlight(color: 'green', note: 'Keep me');
      final first = f.reader.annotations.single;
      await f.openSelectionNote();
      await f.reader.highlight(color: 'blue');
      final saved = (await f.store.execute(LoadAnnotations(first.bookId)))
          .single;
      expect(saved.id, first.id);
      expect(saved.note, 'Keep me');
      expect(saved.color.name, 'blue');
      expect(saved.anchor, first.anchor);
      await f.reader.highlight(
        color: 'pink',
        passage: {
          'anchor': {'page': 1, 'textOffset': 1, 'textLength': 3},
          'text': 'ABC',
        },
      );
      expect((await f.store.execute(LoadAnnotations(first.bookId))).length, 2);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('UIKit fallback accepts only live, visible reader chords', () async {
    final f = await ReaderFixture.create('text.pdf');
    addTearDown(f.dispose);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final keys = <Map<String, dynamic>>[];
    final events = f.reader.events.stream
        .where((event) => event['type'] == 'key')
        .listen(keys.add);
    addTearDown(events.cancel);
    Future<void> shortcut(String key, {String? session}) async {
      final reply = Completer<void>();
      ServicesBinding.instance.channelBuffers.push(
        readerChannel.name,
        readerChannel.codec.encodeMethodCall(
          MethodCall('readerShortcut', {
            'key': key,
            'session': session ?? f.reader.sessionId,
          }),
        ),
        (_) => reply.complete(),
      );
      await reply.future;
      await Future<void>.delayed(Duration.zero);
    }

    await shortcut('r', session: 'previous');
    await shortcut('b');
    await f.event('readerShortcut', {'key': 'f'});
    await f.reader.show(false);
    await shortcut('r');
    expect(keys, isEmpty);
    await f.reader.show(true);
    await shortcut('f');
    await shortcut('r');
    expect(keys.map((e) => e['key']), ['f', 'r']);
    expect(keys.map((e) => e['shift']), [false, true]);
    expect(keys.every((e) => e['meta'] == true), isTrue);
    expect(keys.every((e) => e['session'] == f.reader.sessionId), isTrue);
  });

  test('only the active preview can receive iPad region keys', () async {
    final f = await ReaderFixture.create('text.pdf');
    addTearDown(f.dispose);
    await f.event('regionAvailability', {'available': true});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      bool move() => f.reader.handleRegionKey(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowRight,
          logicalKey: LogicalKeyboardKey.arrowRight,
          timeStamp: Duration.zero,
        ),
        shift: true,
        control: false,
      );
      expect(move(), isFalse);
      await f.reader.beginRegion();
      final old = f.acceptedDispatches.last['request'];
      await f.reader.beginRegion();
      final current = f.acceptedDispatches.last['request'];
      await f.event('regionDismissed', {'request': old});
      expect(move(), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(f.acceptedDispatches.last, containsPair('action', 'regionKey'));
      expect(f.acceptedDispatches.last, containsPair('request', current));
      expect(f.acceptedDispatches.last, containsPair('shiftKey', true));
      await f.event('regionDismissed', {'request': current});
      expect(move(), isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('iPad flush persists the newest edit and only note presence changes reach the renderer', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    addTearDown(f.dispose);
    await f.event('location', {
      'anchor': {'page': 1},
    });
    final inserted = Completer<void>();
    f.onDispatch = (command) async {
      if (command['action'] == 'annotations' && !inserted.isCompleted) {
        inserted.complete();
      }
    };
    await f.reader.toggleBookmark(note: 'First');
    await inserted.future;
    await Future<void>.delayed(Duration.zero);
    f.onDispatch = null;
    expect(
      f.acceptedDispatches.where((e) => e['action'] == 'annotations'),
      hasLength(1),
    );
    final saved = f.reader.annotations.single;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      f.acceptedDispatches.clear();
      gate.calls.clear();
      for (final text in ['A', 'AB', 'ABC', 'ABC', 'Newest 📝']) {
        f.notes.edit(saved, text);
      }
      await f.notes.flush();
      expect(gate.calls.where((c) => c == UpdateAnnotation), hasLength(1));
      expect(
        (await f.store.execute(LoadAnnotations(saved.bookId))).single.note,
        'Newest 📝',
      );
      expect(
        f.acceptedDispatches.where((e) => e['action'] == 'annotations'),
        isEmpty,
      );
      f.notes.edit(f.reader.annotations.single, '');
      await f.notes.flush();
      expect(
        f.acceptedDispatches.where((e) => e['action'] == 'annotations'),
        hasLength(1),
      );
      expect(
        (await f.store.execute(LoadAnnotations(saved.bookId))).single.note,
        isEmpty,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
