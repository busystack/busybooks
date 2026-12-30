import 'package:busybooks/src/annotations/presentation/annotation_popover.dart';
import 'package:busybooks/src/app/design/material.dart' show FilledButton;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/reader_application.dart';
import '../support/reader_fixture.dart';
import '../support/widget_worker.dart';

void main() {
  testWidgets(
    'long iPad notes keep completion and dismissal above the keyboard',
    (tester) async {
      late ReaderFixture fixture;
      await runWorkerAction(tester, () async {
        fixture = await ReaderFixture.create('text.pdf');
        await fixture.openSelectionNote();
        await fixture.reader.highlight(
          color: 'blue',
          note: List.generate(36, (n) => 'Note $n').join('\n'),
        );
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 486);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      late AnnotationPopoverPresentation presentation;
      try {
        await tester.pumpWidget(
          readerTestApplication(
            fixture,
            brightness: Brightness.dark,
            home: Consumer(
              builder: (context, ref, _) {
                presentation = AnnotationPopoverPresentation(
                  ref,
                  fixture.reader,
                  context,
                );
                return const SizedBox.expand();
              },
            ),
          ),
        );
        expect(
          await presentation.show(
            fixture.reader.annotations.single,
            const Rect.fromLTWH(40, 90, 80, 40),
            null,
          ),
          isTrue,
        );
        await tester.pumpAndSettle();
        final edit = find.byTooltip('Edit Note');
        expect(edit.hitTestable(), findsOneWidget);
        await tester.tap(edit);
        await tester.pumpAndSettle();
        final editor = find.byType(EditableText);
        final controller = tester.widget<EditableText>(editor).controller;
        final expected = controller.text;
        controller.selection = TextSelection.collapsed(offset: expected.length);
        for (final inset in [212.0, 268.0, 190.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pumpAndSettle();
          for (final control in [
            find.widgetWithText(FilledButton, 'OK'),
            find.byTooltip('Close'),
          ]) {
            final area = tester.getRect(control);
            expect(area.height, greaterThanOrEqualTo(44));
            expect(area.bottom, lessThanOrEqualTo(486 - inset));
            expect(area.top, greaterThanOrEqualTo(0));
            for (final y in [-0.9, 0.9]) {
              expect(control.hitTestable(at: Alignment(0, y)), findsOneWidget);
            }
          }
          expect(controller.text, expected);
          expect(controller.selection.extentOffset, expected.length);
        }
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(editor, findsNothing);
        expect(edit.hitTestable(), findsOneWidget);
        expect(find.text(expected), findsOneWidget);
        expect(tester.takeException(), isNull);
        await presentation.dismiss();
        await tester.pumpAndSettle();
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
        await runWorkerAction(tester, fixture.dispose);
      }
    },
  );
}
