import 'dart:io';

import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_presentation.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/annotation_store_gate.dart';
import '../../support/reader_application.dart';
import '../../support/reader_fixture.dart';
import '../../support/widget_worker.dart';

enum _Failure { positionSave, cancelAppearance, nativeClose }

void main() {
  const mark = 'annotation-handoff';
  late ReaderFixture f;
  late AnnotationStoreGate store;
  late WorkspaceController workspace;
  late String source, destination, session;

  Future<void> start(WidgetTester tester, {bool annotation = false}) async {
    await runWorkerAction(tester, () async {
      f = await ReaderFixture.create(
        'text.pdf',
        windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        wrapStore: (db) => store = AnnotationStoreGate(db),
      );
      workspace = f.container.read(workspaceControllerProvider.notifier);
      source = f.state.bookId!;
      final file = await File('${f.directory.path}/other.pdf').writeAsBytes([
        ...await File('test/fixtures/text.pdf').readAsBytes(),
        ...'\n% other publication\n'.codeUnits,
      ]);
      destination = (await workspace.preparePath(file.path)).id;
      await store.execute(
        InsertAnnotation(
          ReadingAnnotation({
            'id': mark,
            'bookId': destination,
            'annotationKind': annotation ? 'highlight' : 'bookmark',
            'text': 'Other passage',
            'note': 'Destination note',
            'reference': 'Page 1',
            'anchor': {'page': 0},
            'color': 'yellow',
            'created': 1,
          }),
        ),
      );
    });
    await mountHeaderApplication(tester, f, readingRoute(source));
    await pumpUntilWorker(tester, () => f.reader.interactive);
    // The later scroll to 0.8 is only observable on the outgoing flush.
    await runWorkerAction(tester, () async {
      await f.checkedEvent('location', {
        'anchor': {'page': 0, 'y': 0.1},
        'progress': 0.1,
      });
      await f.reader.flush();
      expect((await workspace.service.loadBook(source)).anchor?['y'], 0.1);
    });
    await runWorkerAction(
      tester,
      () => f.searchController.open(
        category: annotation
            ? BookSearchCategory.annotations
            : BookSearchCategory.bookmarks,
        query: 'Destination note',
        scope: const BookSearchScope.all(),
      ),
    );
    session = f.session;
    f.acknowledgeFlush = false;
  }

  Future<void> dispose(WidgetTester tester) async {
    store.failPosition = false;
    f.onNativeCall = null;
    f.onDispatch = null;
    f.acknowledgeFlush = true;
    await disposeHeaderApplication(tester, f);
  }

  Future<void> capturePosition(Map command) async {
    if (command['action'] != 'flush') return;
    expect(command['session'], session);
    expect(f.state.bookId, source);
    expect(
      f.container
          .read(appRouterProvider)
          .routeInformationProvider
          .value
          .uri
          .path,
      readingRoute(source),
    );
    expect(
      f.container.read(workspaceControllerProvider).openedBook?.id,
      source,
    );
    await f.checkedEvent('location', {
      'session': session,
      'anchor': {'page': 0, 'y': 0.8},
      'progress': 0.3,
    });
    await f.checkedEvent('flushed', {
      'session': session,
      'request': command['request'],
    });
  }

  Future<void> tapResult(WidgetTester tester) =>
      tester.tap(find.byKey(ValueKey('$destination:$mark')));

  Future<void> expectSaved(WidgetTester tester) =>
      runWorkerAction(tester, () async {
        final stored = await workspace.service.loadBook(source);
        expect(stored.anchor, {'page': 0, 'y': 0.8});
      }, settle: false);

  for (final annotation in [false, true]) {
    testWidgets(
      'cross-book ${annotation ? "note" : "bookmark"} saves the last location before switching',
      (tester) async {
        await start(tester, annotation: annotation);
        try {
          f.onDispatch = (command) async {
            if (command['action'] == 'activateAnnotation') {
              await f.checkedEvent('annotationResult', {
                'request': command['request'],
                'id': mark,
                'outcome': 'unresolved',
              });
            } else {
              await capturePosition(command);
            }
          };
          await tapResult(tester);
          await pumpUntilWorker(
            tester,
            () =>
                f.state.bookId == destination &&
                f.session != session &&
                f.session == f.reader.sessionId,
            settle: false,
          );
          await expectSaved(tester);
          await runWorkerAction(tester, () async {
            await workspace.flush();
            expect(
              (await workspace.service.snapshot()).recent.first.bookId,
              destination,
            );
          }, settle: false);
          final action = annotation ? 'activateAnnotation' : 'goto';
          expect(f.dispatches.where((c) => c['action'] == action), isEmpty);
          await runWorkerAction(tester, () async {
            await f.checkedEvent('ready');
            await f.checkedEvent('opened');
          }, settle: false);
          await pumpUntilWorker(
            tester,
            () => f.dispatches.any((c) => c['action'] == action),
          );
          final jump = f.dispatches.singleWhere((c) => c['action'] == action);
          expect(jump['session'], f.session);
          if (annotation) {
            expect(jump['id'], mark);
            expect(f.sidebar.selectedAnnotation, mark);
          } else {
            expect(jump['anchor'], {'page': 0});
          }
        } finally {
          await dispose(tester);
        }
      },
    );
  }

  testWidgets(
    'a bookmark deleted during the final flush restores the source reader',
    (tester) async {
      await start(tester);
      try {
        f.onDispatch = (command) async {
          if (command['action'] != 'flush') return;
          await f.notes.deleteAnnotation(mark, confirm: () async => true);
          await capturePosition(command);
        };
        await tapResult(tester);
        await pumpUntilWorker(
          tester,
          () => f.session != session && f.session == f.reader.sessionId,
          settle: false,
        );
        expect(f.state.bookId, source);
        expect(
          f.container.read(workspaceControllerProvider).openedBook?.id,
          source,
        );
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          readingRoute(source),
        );
        await expectSaved(tester);
        await runWorkerAction(tester, () async {
          await f.checkedEvent('ready');
          await f.checkedEvent('opened');
        }, settle: false);
        await pumpUntilWorker(
          tester,
          () => f.reader.interactive && !f.search.loading,
          settle: false,
        );
        expect(f.dispatches.where((c) => c['action'] == 'goto'), isEmpty);
      } finally {
        await dispose(tester);
      }
    },
  );

  testWidgets(
    'a restored route offers Retry when the old renderer rejects cancellation',
    (tester) async {
      await runWorkerAction(tester, () async {
        f = await ReaderFixture.create(
          'text.pdf',
          windowControls: WindowControlService(nativeWindow: HeaderWindow()),
        );
        source = f.state.bookId!;
        session = f.session;
        workspace = f.container.read(workspaceControllerProvider.notifier);
        destination = (await workspace.preparePath(
          File('test/fixtures/reflowable.epub').absolute.path,
        )).id;
        await workspace.loadBook(destination);
        // Restoration can activate a destination before its surface mounts.
        await f.reader.setWorkspaceVisible(false);
        workspace.activateLoadedBook(destination);
      });
      try {
        f.onDispatch = (command) async {
          if (command['action'] == 'cancelAppearance') {
            throw PlatformException(code: 'dispatch-rejected');
          }
        };
        await mountHeaderApplication(
          tester,
          f,
          readingRoute(destination),
          settle: false,
        );
        await pumpUntilWorker(
          tester,
          () => f.state.failures.isNotEmpty,
          settle: false,
        );
        final rejected = f.state.failures.values.single;
        expect(rejected.session, session);
        expect(f.state.bookId, source);
        expect(f.reader.sessionId, session);
        expect(f.reader.interactive, isFalse);
        expect(f.state.error, isNull);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.textContaining('dispatch-rejected'), findsNothing);

        await tester.tap(find.text('Retry'));
        await pumpUntilWorker(
          tester,
          () =>
              f.state.failures.isNotEmpty &&
              f.state.failures.values.single != rejected,
          settle: false,
        );
        // A delayed action from the previous banner cannot consume the new failure.
        f.onDispatch = null;
        await runWorkerAction(
          tester,
          () => f.reader.recover(rejected),
          settle: false,
        );
        expect(f.reader.sessionId, session);
        await tester.tap(find.text('Retry'));
        await pumpUntilWorker(
          tester,
          () => f.session != session && f.session == f.reader.sessionId,
          settle: false,
        );
        await runWorkerAction(tester, () async {
          await f.checkedEvent('ready');
          await f.checkedEvent('opened');
        }, settle: false);
        await pumpUntilWorker(tester, () => f.reader.interactive);
        expect(f.state.bookId, destination);
        expect(f.state.failures, isEmpty);
        expect(
          f.container.read(workspaceControllerProvider).openedBook?.id,
          destination,
        );
        expect(find.text('Retry'), findsNothing);
      } finally {
        f.onDispatch = null;
        await disposeHeaderApplication(tester, f);
      }
    },
  );

  for (final failure in _Failure.values) {
    final (operation, message) = switch (failure) {
      _Failure.positionSave => ('position save', 'Injected position failure'),
      _Failure.cancelAppearance => (
        'appearance cancellation',
        'cancel-rejected',
      ),
      _Failure.nativeClose => ('native close', 'close-rejected'),
    };
    testWidgets('failed $operation keeps the source book usable', (
      tester,
    ) async {
      await start(tester);
      try {
        store.failPosition = failure == _Failure.positionSave;
        if (store.failPosition) {
          // A pending debounced location must survive a failed source write.
          await runWorkerAction(
            tester,
            () => f.checkedEvent('location', {
              'anchor': {'page': 0, 'y': 0.8},
              'progress': 0.3,
            }),
            settle: false,
          );
        }
        f.onNativeCall = (call) async {
          if (failure == _Failure.nativeClose && call.method == 'close') {
            throw PlatformException(code: message);
          }
          return null;
        };
        f.onDispatch = (command) async {
          if (failure == _Failure.cancelAppearance &&
              command['action'] == 'cancelAppearance') {
            throw PlatformException(code: message);
          }
          await capturePosition(command);
        };
        await tapResult(tester);
        await pumpUntilWorker(
          tester,
          () => find.text('Error').evaluate().isNotEmpty,
        );
        expect(find.textContaining(message), findsNothing);
        expect(
          find.textContaining(
            failure == _Failure.positionSave
                ? 'Reading data is unavailable'
                : 'The action could not be completed',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Close'));
        await pumpUntilWorker(
          tester,
          () =>
              f.reader.interactive &&
              !f.search.loading &&
              find.text('Error').evaluate().isEmpty,
          settle: false,
        );
        expect(
          f.container
              .read(appRouterProvider)
              .routeInformationProvider
              .value
              .uri
              .path,
          readingRoute(source),
        );
        expect(
          f.container.read(workspaceControllerProvider).openedBook?.id,
          source,
        );
        expect(f.state.bookId, source);
        expect(f.reader.sessionId, session);
        expect(
          f.container.read(workspaceControllerProvider).recent.single.bookId,
          source,
        );
        expect(f.state.error, isNull);
        expect(f.reader.interactive, isTrue);
        expect(f.dispatches.where((c) => c['action'] == 'goto'), isEmpty);
        await runWorkerAction(tester, () async {
          expect(
            (await workspace.service.snapshot()).recent.single.bookId,
            source,
          );
          expect(
            (await workspace.service.loadBook(source)).anchor?['y'],
            failure == _Failure.nativeClose ? 0.8 : 0.1,
          );
        }, settle: false);
        if (failure == _Failure.positionSave) {
          final warning = f.state.failures[ReaderOperation.position]!;
          expect(warning.session, session);
          store.failPosition = false;
          f.acknowledgeFlush = true;
          f.onDispatch = null;
          await runWorkerAction(
            tester,
            () => f.reader.recover(warning),
            settle: false,
          );
          await expectSaved(tester);
          expect(f.state.failures, isNot(contains(ReaderOperation.position)));
        }
      } finally {
        await dispose(tester);
      }
    });
  }
}
