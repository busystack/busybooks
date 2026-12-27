import 'dart:async';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/annotation_limits.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/annotation_store_gate.dart';
import '../../support/reader_fixture.dart';

void main() {
  test('native selection ownership keeps reader visible and saves the captured passage and color', () async {
    final f = await ReaderFixture.create('reflowable.epub');
    try {
      f.calls.clear();
      const anchor = {'cfi': 'epubcfi(/6/2!/4/2/1:6)', 'index': 0};
      final owner = await f.selectionMenuOwner({
        'anchor': anchor,
        'text': 'A quiet library',
        'reference': 'Chapter 1',
        'rect': {'x': 30, 'y': 20, 'width': 120, 'height': 24},
      });
      expect(owner.target.session, f.session);
      expect(
        f.calls.where(
          (c) => c.method == 'popover' || c.method == 'capturePopover',
        ),
        isEmpty,
      );
      expect(
        f.calls.where((c) => c.method == 'visible' && c.arguments == false),
        isEmpty,
      );
      await f.event('selection', {'anchor': null, 'text': ''});
      await f.reader.controls.selectionMenuAction(
        owner,
        ReaderSelectionAction.highlight,
        color: 'blue',
      );
      final a = f.reader.annotations.single;
      f.notes.edit(a, 'Keep this passage');
      await f.notes.flush();
      expect(f.reader.annotations.single.anchor, anchor);
      expect(f.reader.annotations.single.note, 'Keep this passage');
      expect(f.reader.annotations.single.color, AnnotationColor.blue);
      expect(f.reader.highlightColor, 'blue');
      await f.reader.controls.selectionMenuAction(
        owner,
        ReaderSelectionAction.highlight,
        color: 'pink',
      );
      await f.event('popoverAction', {
        'presentation': owner.target.presentation,
        'action': 'highlight',
        'note': 'stale',
        'color': 'pink',
      });
      expect(f.reader.annotations, hasLength(1));
      expect(f.reader.annotations.single.note, 'Keep this passage');
      await f.verifyNote(a.id, 'Keep this passage');
    } finally {
      await f.dispose();
    }
  });

  for (final action in [
    ReaderSelectionAction.search,
    ReaderSelectionAction.lookUp,
    ReaderSelectionAction.readAloud,
  ]) {
    test(
      'native selection $action uses the captured passage after blur',
      () async {
        final speech = FixtureSpeech();
        final f = await ReaderFixture.create('text.pdf', speech: speech);
        final events = <Map>[];
        final subscription = f.reader.events.stream.listen(events.add);
        try {
          final owner = await f.selectionMenuOwner({
            'anchor': {'page': 0, 'textOffset': 3, 'textLength': 7},
            'text': '  library  ',
            'reference': 'Page 1',
          });
          await f.event('selection', {'anchor': null, 'text': ''});
          await f.reader.controls.selectionMenuAction(owner, action);
          if (action == ReaderSelectionAction.readAloud) {
            expect(
              speech.calls.singleWhere((c) => c.action == 'speak').args['text'],
              '  library  ',
            );
            expect(
              f.dispatches.lastWhere(
                (c) => c['action'] == 'speaking',
              )['anchor'],
              owner.target.passage!['anchor'],
            );
          } else {
            final type = action == ReaderSelectionAction.search
                ? 'searchSelection'
                : 'lookup';
            await waitForReader(() => events.any((e) => e['type'] == type));
            final event = events.singleWhere((e) => e['type'] == type);
            if (action == ReaderSelectionAction.search) {
              expect(event['text'], '  library  ');
            } else {
              final target = event['target'] as ReaderSelectionTarget;
              expect(target.text, 'library');
              expect(
                target.passage!['anchor'],
                owner.target.passage!['anchor'],
              );
            }
          }
          expect(f.calls.where((c) => c.method == 'popover'), isEmpty);
        } finally {
          await subscription.cancel();
          await f.dispose();
          await speech.dispose();
        }
      },
    );
  }
  test(
    'native selection accepted highlight is drained before closing the book',
    () async {
      late AnnotationStoreGate gate;
      final f = await ReaderFixture.create(
        'text.pdf',
        wrapStore: (s) => gate = AnnotationStoreGate(s),
      );
      try {
        final owner = await f.selectionMenuOwner({
          'anchor': {'page': 0},
          'text': 'Save before close',
        });
        gate.putEntered = Completer<void>();
        gate.putProceed = Completer<void>();
        final saving = f.reader.controls.selectionMenuAction(
          owner,
          ReaderSelectionAction.highlight,
        );
        await gate.putEntered!.future;
        var closed = false;
        final closing = f.reader.close().then((_) => closed = true);
        await waitForReader(
          () => f.dispatches.any((c) => c['action'] == 'flush'),
        );
        expect(closed, false);
        expect(f.calls.where((c) => c.method == 'close'), isEmpty);
        gate.putProceed!.complete();
        await saving;
        await closing;
        final annotations = await f.store.execute(
          LoadAnnotations(owner.target.bookId),
        );
        expect(annotations, hasLength(1));
        expect(annotations.single.text, 'Save before close');
      } finally {
        if (gate.putProceed?.isCompleted == false) gate.putProceed!.complete();
        await f.dispose();
      }
    },
  );
  for (final fixture in ['text.pdf', 'reflowable.epub']) {
    test(
      'native selection preserves $fixture passage when visual focus collapses',
      () async {
        final f = await ReaderFixture.create(fixture);
        final copied = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
        try {
          final anchor = fixture.endsWith('.pdf')
              ? <String, dynamic>{'page': 0, 'textOffset': 0, 'textLength': 9}
              : <String, dynamic>{'cfi': 'epubcfi(/6/2!/4/2/1:0)', 'index': 0};
          final owner = await f.selectionMenuOwner({
            'anchor': anchor,
            'text': '  library\n文字  ',
            'reference': 'Page 1',
          });
          await f.event('selection', {'anchor': null, 'text': ''});
          expect(f.reader.controls.ownsSelectionMenu(owner), isTrue);
          expect(owner.target.passage!['anchor'], anchor);
          await f.reader.controls.selectionMenuAction(
            owner,
            ReaderSelectionAction.copy,
          );
          expect(copied, ['  library\n文字  ']);
          expect(
            f.calls.where(
              (c) => c.method == 'popover' || c.method == 'capturePopover',
            ),
            isEmpty,
          );
        } finally {
          messenger.setMockMethodCallHandler(SystemChannels.platform, null);
          await f.dispose();
        }
      },
    );
  }
  for (final retirement in ['replacement', 'close', 'chrome', 'geometry']) {
    test(
      'native selection rejects $retirement retirement before action delivery',
      () async {
        final f = await ReaderFixture.create('text.pdf');
        try {
          final owner = await f.selectionMenuOwner({
            'anchor': {'page': 0},
            'text': 'Original source',
          });
          if (retirement == 'replacement') {
            await f.event('selection', {
              'anchor': {'page': 1},
              'text': 'Replacement source',
            });
          } else if (retirement == 'close') {
            await f.reader.close();
          } else if (retirement == 'chrome') {
            await f.reader.prepareChromeChange();
          } else {
            await f.reader.updateViewport(
              const Rect.fromLTWH(0, 0, 800, 600),
              bookId: f.state.bookId!,
            );
          }
          expect(f.reader.controls.ownsSelectionMenu(owner), isFalse);
          await f.reader.controls.selectionMenuAction(
            owner,
            ReaderSelectionAction.highlight,
          );
          expect(
            await f.store.execute(LoadAnnotations(owner.target.bookId)),
            isEmpty,
          );
        } finally {
          await f.dispose();
        }
      },
    );
  }
  test('native selection failed highlight creation remains retryable and color changes preserve notes', () async {
    late AnnotationStoreGate gate;
    final f = await ReaderFixture.create(
      'text.pdf',
      wrapStore: (s) => gate = AnnotationStoreGate(s),
    );
    try {
      final owner = await f.selectionMenuOwner({
        'anchor': {'page': 0},
        'text': 'Retained source',
      });
      gate.failPut = true;
      await expectLater(
        f.reader.controls.selectionMenuAction(
          owner,
          ReaderSelectionAction.highlight,
          color: 'green',
        ),
        throwsA(anything),
      );
      final a = f.drafts.sources.values.single;
      f.notes.edit(a, 'Protected note');
      gate.failPut = false;
      await f.notes.flush();
      final request = f.reader.events.stream.firstWhere(
        (e) => e['type'] == 'selectionMenu',
      );
      await f.event('annotation', {'id': a.id});
      final target = (await request)['target'] as ReaderSelectionTarget;
      final menu = (await f.reader.controls.prepareSelectionMenu(
        target,
        dismiss: () async {},
      ))!;
      await f.reader.controls.selectionMenuAction(
        menu,
        ReaderSelectionAction.highlight,
        color: 'pink',
      );
      expect(f.reader.annotations.single.note, 'Protected note');
      expect(f.reader.annotations.single.color, AnnotationColor.pink);
      await f.verifyNote(a.id, 'Protected note');
    } finally {
      gate.failPut = false;
      await f.dispose();
    }
  });
}
