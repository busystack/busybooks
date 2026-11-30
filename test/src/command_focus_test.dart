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
        visible: {
          BusyBooksCommandIds.searchHome: () => false,
          BusyBooksCommandIds.searchCollection: () => false,
        },
        enabled: {BusyBooksCommandIds.search: () => bookEnabled},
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
