import 'dart:async';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/busybooks_design.dart';
import 'package:busybooks/src/app/command_registry.dart';
import 'package:busybooks/src/app/keyboard_shortcut_badge.dart';
import 'package:busybooks/src/app/keyboard_shortcuts_settings.dart';
import 'package:busybooks/src/app/linux/linux_header_style.dart';
import 'package:busybooks/src/app/settings_screen.dart';
import 'package:busybooks/src/app/shortcut_capture.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/core/appearance_rules.dart';
import 'package:busybooks/src/platform/native_menu_service.dart';
import 'package:busybooks/src/reading/presentation/appearance_panel.dart';
import 'package:busybooks/src/reading/presentation/font_chooser.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

class HeldShortcutSettings extends FixtureSettings {
  bool hold = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<void> save(Map<String, dynamic> json) async {
    if (hold) {
      if (!entered.isCompleted) entered.complete();
      await release.future;
    }
  }
}

// The opt-in allocation probe talks only to this test's authenticated loopback
// VM service, rather than the widget binding's deliberately mocked HTTP client.
void main() {
  testWidgets(
    'production Reading Settings use filled groups for every scope and format',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'reflowable.epub',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        final id = f.state.bookId!;
        await mountHeaderApplication(
          tester,
          f,
          '/settings?page=reading&returnTo=/read/$id',
        );
        void filled() {
          final groups = tester
              .widgetList<BusyBooksGroupedList>(
                find.byType(BusyBooksGroupedList),
              )
              .toList();
          expect(groups, isNotEmpty);
          expect(groups.every((g) => g.filled), isTrue);
          final list = tester.widget<ListView>(find.byType(ListView).last);
          expect(list.padding, BusyBooksInsets.settingsPage);
        }

        filled();
        final scope = find.byKey(const ValueKey('reading-settings-scope'));
        expect(
          find.descendant(
            of: scope,
            matching: find.byType(BusyBooksComboRow<bool>),
          ),
          findsOneWidget,
        );
        Future<void> selectFormat(String label) async {
          await chooseNativeMenu(
            tester,
            find.descendant(
              of: scope,
              matching: find.byType(BusyBooksComboRow<ReadingProfile>),
            ),
            label,
          );
          filled();
        }

        await selectFormat('PDF Defaults');
        expect(
          tester
              .widget<ReadingAppearanceControls>(
                find.byType(ReadingAppearanceControls),
              )
              .rules
              .profile,
          ReadingProfile.pdf,
        );
        expect(find.text('Font family'), findsNothing);
        await selectFormat('Comic Reading Defaults');
        expect(
          tester
              .widget<ReadingAppearanceControls>(
                find.byType(ReadingAppearanceControls),
              )
              .rules
              .profile,
          ReadingProfile.comic,
        );
        expect(find.text('Page color'), findsNothing);
        await selectFormat('Reflowable Reading Defaults');
        await tester.ensureVisible(find.text('More Typography'));
        await tester.tap(find.text('More Typography'));
        await tester.pumpAndSettle();
        filled();
        expect(find.text('Font weight'), findsOneWidget);
        await tester.ensureVisible(scope);
        await chooseNativeMenu(
          tester,
          find.descendant(
            of: scope,
            matching: find.byType(BusyBooksComboRow<bool>),
          ),
          f.reader.book!.title,
        );
        expect(
          tester
              .widget<ReadingAppearanceControls>(
                find.byType(ReadingAppearanceControls),
              )
              .defaults,
          isFalse,
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('appearance-save-defaults')),
          200,
          scrollable: find
              .descendant(
                of: find.byType(ReadingAppearanceControls),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(
          find.byKey(const ValueKey('appearance-save-defaults')),
          findsOneWidget,
        );
        await tester.ensureVisible(find.byKey(const ValueKey('font-family')));
        await tester.tap(find.byKey(const ValueKey('font-family')));
        await pumpUntilWorker(
          tester,
          () => find.byType(ReadingFontChooser).evaluate().isNotEmpty,
        );
        expect(find.widgetWithText(FilledButton, 'Close'), findsOneWidget);
        await pumpUntilWorker(
          tester,
          () =>
              find
                  .widgetWithText(FilledButton, 'Retry')
                  .evaluate()
                  .isNotEmpty ||
              find
                  .widgetWithText(FilledButton, 'Refresh')
                  .evaluate()
                  .isNotEmpty,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('font-family')), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  testWidgets(
    'production shortcut Settings retain grouped badges, recording ownership and binding transactions',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(
          tester,
          f,
          '/settings?page=shortcuts&returnTo=/read/${f.state.bookId}',
        );
        expect(
          tester
              .widgetList<BusyBooksGroupedList>(
                find.byType(BusyBooksGroupedList),
              )
              .every((g) => g.filled),
          isTrue,
        );
        expect(find.byType(BusyBooksKeyboardShortcutBadge), findsWidgets);
        const command = BusyBooksCommandIds.bookmark;
        final row = find.byKey(ValueKey('shortcut-edit-$command'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('record-shortcut'))
              .evaluate()
              .isNotEmpty,
        );
        expect(BusyBooksShortcutCapture.suppressing, isFalse);
        expect(find.text('Current shortcut'), findsOneWidget);
        expect(find.byType(TextFormField), findsNothing);
        expect(
          tester
              .widget<ElevatedButton>(
                find.byKey(const ValueKey('assign-shortcut')),
              )
              .onPressed,
          isNull,
        );
        await tester.tap(find.byKey(const ValueKey('record-shortcut')));
        await tester.pumpAndSettle();
        expect(BusyBooksShortcutCapture.suppressing, isTrue);
        // GTK can synchronize an already enabled lock mode while recording.
        // This is not a user candidate and must not retain capture ownership.
        HardwareKeyboard.instance.handleKeyEvent(
          const KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.numLock,
            logicalKey: LogicalKeyboardKey.numLock,
            timeStamp: Duration.zero,
            synthesized: true,
          ),
        );
        await tester.pump();
        expect(find.text('Proposed shortcut'), findsNothing);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.f7);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(BusyBooksShortcutCapture.suppressing, isFalse);
        expect(find.text('Proposed shortcut'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('assign-shortcut')));
        await pumpUntilWorker(
          tester,
          () => find.byType(BusyBooksDialogShell).evaluate().isEmpty,
        );
        final changed = f.container
            .read(appSettingsControllerProvider)
            .shortcutOverrides[command]!;
        expect(changed.key, LogicalKeyboardKey.f7);
        expect(changed.control && changed.alt, isTrue);
        await tester.tap(row);
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('record-shortcut'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('record-shortcut')));
        await tester.pumpAndSettle();
        // Escape cancels recording first; subsequent Escape dismisses the editor.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(BusyBooksShortcutCapture.suppressing, isFalse);
        expect(find.byType(BusyBooksDialogShell), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(BusyBooksDialogShell), findsNothing);
        expect(
          f.container
              .read(appSettingsControllerProvider)
              .shortcutOverrides[command],
          changed,
        );
        await tester.tap(row);
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('record-shortcut'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('record-shortcut')));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('assign-shortcut')));
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('shortcut-feedback'))
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byType(BusyBooksDialogShell), findsOneWidget);
        expect(
          f.container
              .read(appSettingsControllerProvider)
              .shortcutOverrides[command],
          changed,
        );
        expect(
          find.text('This shortcut overlaps these actions:'),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('remove-shortcut'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('remove-shortcut')));
        await pumpUntilWorker(
          tester,
          () => find.byType(BusyBooksDialogShell).evaluate().isEmpty,
        );
        expect(
          f.container
              .read(appSettingsControllerProvider)
              .shortcutOverrides
              .containsKey(command),
          isTrue,
        );
        expect(
          f.container
              .read(appSettingsControllerProvider)
              .shortcutOverrides[command],
          isNull,
        );
        await tester.tap(row);
        await pumpUntilWorker(
          tester,
          () => find
              .byKey(const ValueKey('restore-shortcut-default'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(
          find.byKey(const ValueKey('restore-shortcut-default')),
        );
        await pumpUntilWorker(
          tester,
          () => find.byType(BusyBooksDialogShell).evaluate().isEmpty,
        );
        expect(
          f.container
              .read(appSettingsControllerProvider)
              .shortcutOverrides
              .containsKey(command),
          isFalse,
        );
        expect(BusyBooksShortcutCapture.suppressing, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        if (HardwareKeyboard.instance.isLogicalKeyPressed(
          LogicalKeyboardKey.numLock,
        )) {
          HardwareKeyboard.instance.handleKeyEvent(
            const KeyUpEvent(
              physicalKey: PhysicalKeyboardKey.numLock,
              logicalKey: LogicalKeyboardKey.numLock,
              timeStamp: Duration.zero,
              synthesized: true,
            ),
          );
        }
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  for (final backdrop in [true, false]) {
    testWidgets(
      'production shortcut save cannot pop Settings after ${backdrop ? 'backdrop' : 'Escape'} dismissal',
      (tester) async {
        final settings = HeldShortcutSettings();
        late ReaderFixture f;
        await runWorkerAction(tester, () async {
          f = await ReaderFixture.create(
            'text.pdf',
            settingsStore: settings,
            windowControls: WindowControlService(nativeWindow: HeaderWindow()),
          );
        });
        try {
          final target =
              '/settings?page=shortcuts&returnTo=/read/${f.state.bookId}';
          await mountHeaderApplication(tester, f, target);
          final router = f.container.read(appRouterProvider);
          final origin = router.routeInformationProvider.value.uri;
          final id = f.state.bookId;
          final row = find.byKey(
            const ValueKey('shortcut-edit-reader.bookmark'),
          );
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await tester.tap(row);
          await pumpUntilWorker(
            tester,
            () => find
                .byKey(const ValueKey('remove-shortcut'))
                .evaluate()
                .isNotEmpty,
          );
          settings.hold = true;
          await tester.tap(find.byKey(const ValueKey('remove-shortcut')));
          await pumpUntilWorker(
            tester,
            () => settings.entered.isCompleted,
            settle: false,
          );
          // Pop the editor but keep its reverse transition mounted. Persistence
          // completes in that interval, exactly as in the confined desktop run.
          if (backdrop) {
            await tester.tapAt(const Offset(100, 400));
          } else {
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.byType(BusyBooksDialogShell), findsOneWidget);
          settings.release.complete();
          await pumpUntilWorker(
            tester,
            () => find.byType(BusyBooksDialogShell).evaluate().isEmpty,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(f.container.read(appRouterProvider), same(router));
          expect(router.routeInformationProvider.value.uri, origin);
          expect(find.byType(KeyboardShortcutsSettings), findsOneWidget);
          expect(f.state.bookId, id);
          expect(BusyBooksShortcutCapture.suppressing, isFalse);
          expect(
            f.container
                .read(appSettingsControllerProvider)
                .shortcutOverrides
                .containsKey(BusyBooksCommandIds.bookmark),
            isTrue,
          );
        } finally {
          if (!settings.release.isCompleted) settings.release.complete();
          await disposeHeaderApplication(tester, f);
        }
      },
    );
  }

  testWidgets(
    'Settings adapts its navigation and Data uses the semantic view surface',
    (tester) async {
      late ReaderFixture f;
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
      });
      try {
        await mountHeaderApplication(tester, f, '/settings');
        expect(find.byType(SettingsScreen), findsOneWidget);
        final content = find.byKey(const ValueKey('settings-content-surface'));
        expect(
          tester.widget<ColoredBox>(content).color,
          BusyBooksSurfaceColors.of(tester.element(content)).view,
        );
        for (final label in ['Back', 'Main Menu']) {
          expect(
            find.ancestor(
              of: headerButton(label),
              matching: find.byType(BusyBooksLinuxHeaderControlGroup),
            ),
            findsOneWidget,
          );
        }
        final category = find.byType(BusyBooksSidebarNavigationTile).first;
        expect(tester.getRect(category).left, BusyBooksInsets.sidebarList.left);
        expect(
          tester.getRect(category).right,
          BusyBooksSizes.sidebarWidth - BusyBooksInsets.sidebarList.right,
        );
        tester.view.physicalSize = const Size(540, 850);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-page-selector')),
          findsOneWidget,
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel(nativeMenuChannelName),
              (call) async {
                if (call.method != 'show') return null;
                final entries = nativeLeaves(
                  (call.arguments as Map)['entries'] as List,
                );
                return entries.indexWhere((e) => e['label'] == 'Data');
              },
            );
        await tester.tap(find.byKey(const ValueKey('settings-page-selector')));
        await tester.pumpAndSettle();
        expect(find.text('Back Up Reading Data'), findsOneWidget);
        expect(find.text('Restore Backup'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeHeaderApplication(tester, f);
      }
    },
  );
}
