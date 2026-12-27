import 'package:busybooks/src/app/command_focus.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keymap_controller.dart';
import 'package:busybooks/src/app/shortcut_binding.dart';
import 'package:busybooks/src/app/command_shortcuts.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/busybooks_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'native chords use logical keys and preserve keypad and Unicode input',
    () {
      for (final (key, code, logical) in [
        ('Home', 'Home', LogicalKeyboardKey.home),
        ('End', 'End', LogicalKeyboardKey.end),
        ('Tab', 'Tab', LogicalKeyboardKey.tab),
        ('ArrowUp', 'ArrowUp', LogicalKeyboardKey.arrowUp),
        ('ArrowDown', 'ArrowDown', LogicalKeyboardKey.arrowDown),
        ('Backspace', 'Backspace', LogicalKeyboardKey.backspace),
        ('Delete', 'Delete', LogicalKeyboardKey.delete),
        ('Enter', 'Enter', LogicalKeyboardKey.enter),
        ('Enter', 'NumpadEnter', LogicalKeyboardKey.numpadEnter),
        ('4', 'Numpad4', LogicalKeyboardKey.numpad4),
        ('+', 'NumpadAdd', LogicalKeyboardKey.numpadAdd),
        ('+', 'Equal', LogicalKeyboardKey.equal),
        ('?', 'Slash', LogicalKeyboardKey.slash),
        ('F24', 'F24', LogicalKeyboardKey.f24),
        ('Z', 'KeyY', LogicalKeyboardKey.keyZ),
        ('Ä', 'Quote', const LogicalKeyboardKey(0xe4)),
        ('𐐀', '', const LogicalKeyboardKey(0x10428)),
      ]) {
        expect(
          BusyBooksKeyBinding.fromNativeEvent({
            'key': key,
            'code': code,
            'alt': true,
            'shift': true,
          }),
          BusyBooksKeyBinding(logical, alt: true, shift: true),
          reason: code,
        );
      }
      for (final event in <Map<String, dynamic>>[
        {},
        {'key': 1},
        {'key': 'F25'},
        {'key': 'Dead'},
        {'key': 'Control'},
        {'key': 'x', 'control': 'yes'},
        {'key': 'z', 'code': 4},
        {'key': 'a', 'isComposing': true},
        {'key': 'a', 'altGraph': true},
      ]) {
        expect(BusyBooksKeyBinding.fromNativeEvent(event), isNull);
      }
    },
  );

  test(
    'native repeat follows the effective Flutter activator, including aliases',
    () {
      const next = BusyBooksCommandIds.next;
      final defaults = BusyBooksCommandCatalog.create(
        executions: {next: () {}},
      );
      const arrow = BusyBooksKeyBinding(LogicalKeyboardKey.arrowRight);
      const page = BusyBooksKeyBinding(LogicalKeyboardKey.pageDown);
      const custom = BusyBooksKeyBinding(LogicalKeyboardKey.home, alt: true);
      expect(defaults.commandForNativeBinding(arrow, repeat: true)?.id, next);
      expect(defaults.commandForNativeBinding(page, repeat: true), isNull);
      final mapped = defaults.withOverrides({next: custom});
      expect(mapped.commandForNativeBinding(arrow), isNull);
      expect(mapped.commandForNativeBinding(custom)?.id, next);
      expect(mapped.commandForNativeBinding(custom, repeat: true), isNull);
    },
  );

  test(
    'a remapped command uses live availability for every dispatch path',
    () async {
      const id = BusyBooksCommandIds.open;
      const binding = BusyBooksKeyBinding(LogicalKeyboardKey.f8);
      var availability = CommandAvailability.hidden;
      var calls = 0;
      final registry = BusyBooksCommandCatalog.create(
        executions: {id: () => calls++},
        policy: (command, _) =>
            command == id ? availability : CommandAvailability.enabled,
      ).withOverrides({id: binding});
      bool ownsKey() => registry
          .shortcutIntents(
            scopes: {BusyBooksCommandScope.application},
            intentFor: BusyBooksCommandIntent.new,
          )
          .values
          .whereType<BusyBooksCommandIntent>()
          .any((intent) => intent.commandId == id);

      expect(ownsKey(), isFalse);
      expect(registry.visibleCommands(), isNot(contains(registry[id])));
      expect(registry.commandForNativeBinding(binding), isNull);
      expect(await registry.execute(id), isFalse);
      availability = CommandAvailability.disabled;
      expect(ownsKey(), isTrue);
      expect(registry.visibleCommands(), contains(registry[id]));
      expect(registry.commandForNativeBinding(binding), isNull);
      expect(await registry.execute(id), isFalse);
      availability = CommandAvailability.enabled;
      expect(registry.commandForNativeBinding(binding)?.id, id);
      expect(await registry.execute(id), isTrue);
      expect(calls, 1);
    },
  );

  test('new category defaults yield to saved assignments and Marks keeps its binding', () {
    final catalog = BusyBooksCommandCatalog.metadata;
    final marks = catalog[BusyBooksCommandIds.annotations]!.shortcut!.label;
    expect(marks, 'Ctrl+Shift+H');
    final registry = effectiveCommandRegistry(catalog, {
      BusyBooksCommandIds.open: const BusyBooksKeyBinding(
        LogicalKeyboardKey.keyD,
        control: true,
        shift: true,
      ),
      BusyBooksCommandIds.settings: const BusyBooksKeyBinding(
        LogicalKeyboardKey.keyR,
        control: true,
        shift: true,
      ),
    });
    expect(registry[BusyBooksCommandIds.searchBooks]!.shortcut, isNull);
    expect(registry[BusyBooksCommandIds.searchRecent]!.shortcut, isNull);
    expect(registry[BusyBooksCommandIds.searchBookmarks]!.shortcut, isNull);
  });

  test('retired view shortcuts do not bind page commands', () {
    final effective = effectiveCommandRegistry(
      BusyBooksCommandCatalog.metadata,
      {
        'book.viewSplit': const BusyBooksKeyBinding(
          LogicalKeyboardKey.digit3,
          control: true,
          alt: true,
        ),
        'reader.addNote': const BusyBooksKeyBinding(
          LogicalKeyboardKey.keyN,
          control: true,
          shift: true,
        ),
      },
    );
    expect(effective['book.viewSplit'], isNull);
    expect(effective['book.viewNotebook'], isNull);
    expect(effective['reader.addNote'], isNull);
    expect(effective[BusyBooksCommandIds.addRegion]!.shortcut, isNull);
  });

  test(
    'Home Search has its own binding and leaves saved Search bindings intact',
    () {
      const home = BusyBooksKeyBinding(LogicalKeyboardKey.f6);
      const collection = BusyBooksKeyBinding(LogicalKeyboardKey.f7);
      const reader = BusyBooksKeyBinding(LogicalKeyboardKey.f8);
      final registry = effectiveCommandRegistry(
        BusyBooksCommandCatalog.metadata,
        {
          BusyBooksCommandIds.searchHome: home,
          BusyBooksCommandIds.searchCollection: collection,
          BusyBooksCommandIds.search: reader,
        },
      );
      expect(defaultBinding(registry[BusyBooksCommandIds.searchHome]!), home);
      expect(
        defaultBinding(registry[BusyBooksCommandIds.searchCollection]!),
        collection,
      );
      expect(defaultBinding(registry[BusyBooksCommandIds.search]!), reader);
    },
  );

  testWidgets(
    'Search editing accepts function commands while IME composition owns input',
    (tester) async {
      final commands = <String>[];
      var composing = false;
      final query = TextEditingController(text: 'a query');
      addTearDown(query.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: BusyBooksCommandShortcuts(
            isComposing: () => composing,
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.f8): BusyBooksCommandIntent(
                BusyBooksCommandIds.sidebar,
              ),
              SingleActivator(LogicalKeyboardKey.f11): BusyBooksCommandIntent(
                BusyBooksCommandIds.fullScreen,
              ),
            },
            child: Actions(
              actions: {
                BusyBooksCommandIntent: CallbackAction<BusyBooksCommandIntent>(
                  onInvoke: (intent) => commands.add(intent.commandId),
                ),
              },
              child: Scaffold(
                body: BusyBooksSearchField(controller: query, autofocus: true),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.sendKeyEvent(LogicalKeyboardKey.f11);
      expect(commands, [
        BusyBooksCommandIds.sidebar,
        BusyBooksCommandIds.fullScreen,
      ]);
      expect(query.text, 'a query');
      composing = true;
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      expect(commands, hasLength(2));
    },
  );

  testWidgets(
    'visible book Search owns Ctrl+F while Collection Search is hidden',
    (tester) async {
      var bookSearches = 0, collectionSearches = 0, bookEnabled = true;
      final registry = BusyBooksCommandCatalog.create(
        executions: {
          BusyBooksCommandIds.search: () => bookSearches++,
          BusyBooksCommandIds.searchCollection: () => collectionSearches++,
        },
        policy: (id, _) => switch (id) {
          BusyBooksCommandIds.searchHome ||
          BusyBooksCommandIds.searchCollection => CommandAvailability.hidden,
          BusyBooksCommandIds.search => CommandAvailability.enableIf(
            bookEnabled,
          ),
          _ => CommandAvailability.enabled,
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BusyBooksCommandShortcuts(
            shortcuts: registry.shortcutIntents(
              scopes: const {
                BusyBooksCommandScope.application,
                BusyBooksCommandScope.documentView,
              },
              intentFor: BusyBooksCommandIntent.new,
            ),
            child: Actions(
              actions: {
                BusyBooksCommandIntent: CallbackAction<BusyBooksCommandIntent>(
                  onInvoke: (intent) {
                    registry.execute(intent.commandId);
                    return null;
                  },
                ),
              },
              child: const Focus(autofocus: true, child: SizedBox.expand()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(bookSearches, 1);
      expect(collectionSearches, 0);
      bookEnabled = false;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(bookSearches, 1);
      expect(collectionSearches, 0);
    },
  );

  testWidgets(
    'paging keys preserve search editing and button activation while publication focus retains paging',
    (tester) async {
      var pages = 0, activated = 0;
      final book = BusyBooksPublicationFocusNode(),
          button = FocusNode(),
          query = TextEditingController(text: 'quiet library');
      addTearDown(book.dispose);
      addTearDown(button.dispose);
      addTearDown(query.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: BusyBooksCommandShortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.space): BusyBooksCommandIntent(
                BusyBooksCommandIds.next,
              ),
              SingleActivator(LogicalKeyboardKey.pageDown):
                  BusyBooksCommandIntent(BusyBooksCommandIds.next),
              SingleActivator(LogicalKeyboardKey.keyA, control: true):
                  BusyBooksCommandIntent(BusyBooksCommandIds.bookmark),
            },
            child: Actions(
              actions: {
                BusyBooksCommandIntent: CallbackAction<BusyBooksCommandIntent>(
                  onInvoke: (_) {
                    pages++;
                    return null;
                  },
                ),
              },
              child: Scaffold(
                body: Column(
                  children: [
                    BusyBooksSearchField(controller: query, autofocus: true),
                    BusyBooksPushButton.standard(
                      focusNode: button,
                      onPressed: () => activated++,
                      child: const Text('Fixture action'),
                    ),
                    Focus(
                      focusNode: book,
                      child: const SizedBox(width: 200, height: 200),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(pages, 0);
      expect(
        query.selection,
        TextSelection(baseOffset: 0, extentOffset: query.text.length),
      );
      button.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(activated, 1);
      expect(pages, 0);
      book.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(pages, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
