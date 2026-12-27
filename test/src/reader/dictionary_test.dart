import 'dart:async';

import 'package:busybooks/l10n/generated/app_localizations.dart';
import 'package:busybooks/src/app/command_focus.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/application/dictionary_service.dart';
import 'package:busybooks/src/reading/presentation/reader_panel.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

class ControlledDictionary implements DictionaryService {
  final terms = <String>[];
  final pending = <Completer<DictionaryResult>>[];
  final cancelled = <int>[];
  @override
  DictionaryRequest lookup(String term) {
    final index = pending.length;
    terms.add(term);
    final completion = Completer<DictionaryResult>();
    pending.add(completion);
    return DictionaryRequest(completion.future, () => cancelled.add(index));
  }

  void complete(
    int index, {
    DictionaryStatus status = DictionaryStatus.ready,
  }) => pending[index].complete(
    DictionaryResult(
      status,
      sections: const [
        DictionarySection('English', 'Noun', ['A controlled definition.']),
      ],
      entry: status == DictionaryStatus.ready
          ? WiktionaryService.entryUri(terms[index])
          : null,
    ),
  );
}

List<Map> lookupUpdates(ReaderFixture f) => f.lookupUpdates;

Future<void> startLookup(ReaderFixture f, String term) async {
  await f.event('selection', {
    'anchor': {'page': 0, 'textOffset': 0, 'textLength': term.length},
    'text': term,
    'settled': false,
  });
  final target = await f.reader.controls.prepareLookup();
  expect(target, isNotNull);
  await f.reader.controls.lookup(target!);
}

void main() {
  testWidgets(
    'dictionary selection and Main Menu share consent and the complete captured term',
    (tester) async {
      final service = ControlledDictionary();
      late ReaderFixture f;
      final launched = <String>[];
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(launcher, (call) async {
            launched.add((call.arguments as Map)['url'] as String);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(launcher, null),
      );
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          dictionary: service,
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Completer<int?>? choice;
      Map? selectionMenu;
      messenger.setMockMethodCallHandler(
        const MethodChannel(nativeMenuChannelName),
        (call) async {
          if (call.method == 'show') {
            selectionMenu = call.arguments as Map;
            choice = Completer<int?>();
            return choice!.future;
          }
          if (call.method == 'dismiss' && choice?.isCompleted == false) {
            choice!.complete(null);
          }
          return null;
        },
      );
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        await runWorkerAction(
          tester,
          () => f.searchController.open(category: BookSearchCategory.bookText),
        );
        for (final selectionAction in [true, false]) {
          selectionMenu = null;
          await runWorkerAction(
            tester,
            () => f.event('selection', {
              'anchor': {'page': 0, 'textOffset': 0, 'textLength': 9},
              'text': '  ice cream  ',
              'settled': true,
            }),
          );
          await pumpUntilWorker(tester, () => selectionMenu != null);
          expect(service.terms, hasLength(selectionAction ? 0 : 1));
          if (selectionAction) {
            final entries = nativeLeaves(selectionMenu!['entries'] as List);
            choice!.complete(
              entries.indexWhere((e) => e['label'] == 'Look Up'),
            );
          } else {
            unawaited(
              appCommands(tester).execute(BusyBooksCommandIds.dictionary),
            );
          }
          await pumpUntilWorker(
            tester,
            () => find
                .widgetWithText(ElevatedButton, 'Look Up')
                .evaluate()
                .isNotEmpty,
          );
          expect(service.terms, hasLength(selectionAction ? 0 : 1));
          await tester.tap(find.widgetWithText(ElevatedButton, 'Look Up'));
          await pumpUntilWorker(
            tester,
            () => service.terms.length == (selectionAction ? 1 : 2),
            settle: false,
          );
          expect(f.panelSnapshot['kind'], 'lookup');
          expect(f.panelSnapshot['lookupTerm'], 'ice cream');
          final index = service.terms.length - 1;
          service.complete(index);
          await pumpUntilWorker(
            tester,
            () => lookupUpdates(f).last['lookup']['status'] == 'ready',
          );
          expect(launched, hasLength(index));
          await runWorkerAction(tester, () => f.action('lookupFullEntry'));
          await pumpUntilWorker(tester, () => launched.length == index + 1);
          expect(Uri.parse(launched.last).pathSegments, ['wiki', 'ice cream']);
          await runWorkerAction(
            tester,
            () => selectionAction
                ? f.reader.dismissReaderControls()
                : f.reader.dismissReaderControls(),
          );
          await pumpUntilWorker(
            tester,
            () =>
                FocusManager.instance.primaryFocus
                    is BusyBooksPublicationFocusNode,
          );
          expect(
            FocusManager.instance.primaryFocus,
            isA<BusyBooksPublicationFocusNode>(),
          );
        }
        expect(service.terms, ['ice cream', 'ice cream']);
        expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
      } finally {
        if (choice?.isCompleted == false) choice!.complete(null);
        messenger.setMockMethodCallHandler(
          const MethodChannel(nativeMenuChannelName),
          null,
        );
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  test('dictionary reverse completion only updates the newest lookup and full entry', () async {
    final service = ControlledDictionary();
    final f = await ReaderFixture.create('text.pdf', dictionary: service);
    final events = <Map>[];
    final subscription = f.reader.events.stream.listen(events.add);
    try {
      await startLookup(f, 'first phrase');
      await waitForReader(() => service.terms.length == 1);
      await startLookup(f, 'café au lait');
      await waitForReader(() => service.terms.length == 2);
      expect(service.cancelled, contains(0));
      service.complete(1);
      await waitForReader(
        () => lookupUpdates(f).last['lookup']['status'] == 'ready',
      );
      final count = lookupUpdates(f).length;
      service.complete(0);
      await Future<void>.delayed(Duration.zero);
      expect(lookupUpdates(f), hasLength(count));
      expect(lookupUpdates(f).last['lookupTerm'], 'café au lait');
      await f.action('lookupFullEntry');
      await Future<void>.delayed(Duration.zero);
      final entry = events.singleWhere((e) => e['type'] == 'dictionaryEntry');
      expect(
        Uri.parse(entry['url'] as String).pathSegments.last,
        'café au lait',
      );
    } finally {
      await subscription.cancel();
      await f.dispose();
    }
  });

  for (final transition in [
    'dismiss',
    'outside dismissal',
    'Notebook',
    'book switch',
    'replacement lookup',
  ]) {
    test(
      'dictionary $transition invalidates pending replies without reopening or focusing',
      () async {
        final service = ControlledDictionary();
        final f = await ReaderFixture.create('text.pdf', dictionary: service);
        try {
          await startLookup(f, 'ice cream');
          await waitForReader(() => service.terms.isNotEmpty);
          switch (transition) {
            case 'dismiss':
              await f.reader.dismissReaderControls();
            case 'outside dismissal':
              await f.reader.dismissReaderControls();
            case 'Notebook':
              await f.reader.suspend();
            case 'book switch':
              final next = await f.container
                  .read(workspaceControllerProvider.notifier)
                  .openPath(p.absolute('test/fixtures/mixed-pages.pdf'));
              await f.reader.open(next.books.single.id);
            case 'replacement lookup':
              await startLookup(f, 'replacement');
          }
          final calls = f.calls.length;
          service.complete(0);
          await Future<void>.delayed(const Duration(milliseconds: 10));
          expect(
            f.calls
                .skip(calls)
                .where(
                  (c) => [
                    'popover',
                    'popoverResult',
                    'focus',
                    'dismissReaderControls',
                  ].contains(c.method),
                ),
            isEmpty,
          );
          expect(service.cancelled, contains(0));
        } finally {
          await f.dispose();
        }
      },
    );
  }

  test('dictionary retry handles each failure with the same term and no navigation', () async {
    final service = ControlledDictionary();
    final f = await ReaderFixture.create('text.pdf', dictionary: service);
    try {
      await startLookup(f, 'café au lait');
      for (final status in [
        DictionaryStatus.missing,
        DictionaryStatus.offline,
        DictionaryStatus.timeout,
        DictionaryStatus.invalid,
        DictionaryStatus.unavailable,
        DictionaryStatus.ready,
      ]) {
        await waitForReader(
          () => service.pending.isNotEmpty && !service.pending.last.isCompleted,
        );
        service.complete(service.pending.length - 1, status: status);
        await waitForReader(
          () => lookupUpdates(f).last['lookup']['status'] == status.name,
        );
        if (status != DictionaryStatus.ready) await f.action('lookupRetry');
      }
      expect(service.terms.toSet(), {'café au lait'});
      expect(f.dispatches.where((d) => d['action'] == 'goto'), isEmpty);
    } finally {
      await f.dispose();
    }
  });

  test('current page no-text status clears on text pages and never disables document search', () async {
    final f = await ReaderFixture.create('text.pdf');
    try {
      await f.event('location', {
        'anchor': {'page': 0},
        'noText': true,
      });
      expect(f.reader.currentPageHasNoText, true);
      f.reader.search('library');
      await waitForReader(
        () => f.dispatches.any((c) => c['action'] == 'search'),
      );
      await f.event('location', {
        'anchor': {'page': 1},
        'noText': false,
      });
      expect(f.reader.currentPageHasNoText, false);
      await f.event('location', {
        'anchor': {'page': 2},
      });
      expect(f.reader.currentPageHasNoText, false);
    } finally {
      await f.dispose();
    }
  });

  test(
    'lookup consent target cannot act after replacement or leaving Reading',
    () async {
      final service = ControlledDictionary();
      final f = await ReaderFixture.create('text.pdf', dictionary: service);
      try {
        await f.openSelectionNote();
        final target = await f.reader.controls.prepareLookup();
        await f.reader.dismissReaderControls();
        await f.reader.controls.lookup(target!);
        expect(f.state.panel, isNull);
        await f.openSelectionNote();
        final leaving = await f.reader.controls.prepareLookup();
        await f.reader.suspend();
        await f.reader.controls.lookup(leaving!);
        expect(service.terms, isEmpty);
      } finally {
        await f.dispose();
      }
    },
  );

  testWidgets(
    'primary lookup shows loading errors retry full entry and Escape',
    (tester) async {
      final dictionary = ControlledDictionary();
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          dictionary: dictionary,
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/read/${f.state.bookId}');
        await runWorkerAction(
          tester,
          () => startLookup(f, 'ice cream'),
          settle: false,
        );
        await pumpUntilWorker(
          tester,
          () => dictionary.terms.isNotEmpty,
          settle: false,
        );
        await tester.pump();
        expect(find.text('ice cream'), findsOneWidget);
        final l = AppLocalizations.of(
          tester.element(find.byType(ReaderInformationPanel)),
        );
        expect(find.text(l.lookupLoading), findsOneWidget);
        dictionary.complete(0, status: DictionaryStatus.offline);
        await pumpUntilWorker(
          tester,
          () => f.state.panel?.lookup['status'] == 'offline',
        );
        expect(find.text(l.lookupOffline), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lookup-retry')));
        await pumpUntilWorker(
          tester,
          () => dictionary.terms.length == 2,
          settle: false,
        );
        dictionary.complete(1);
        await pumpUntilWorker(
          tester,
          () => f.state.panel?.lookup['status'] == 'ready',
        );
        expect(find.text('1. A controlled definition.'), findsOneWidget);
        expect(find.byKey(const ValueKey('lookup-full-entry')), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(f.state.panel, isNull);
        expect(find.byType(ReaderInformationPanel), findsNothing);
        expect(f.calls.where((c) => c.method == 'popover'), isEmpty);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
}
