import 'package:flutter_test/flutter_test.dart';

Future<void> pumpUntilWorker(
  WidgetTester tester,
  bool Function() done, {
  bool settle = true,
}) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > const Duration(seconds: 60)) {
      fail('Expected widget transition did not complete');
    }
    // Drive route transitions as well as storage callbacks. A modal's result
    // now waits for its reverse animation and actual widget removal.
    await tester.pump(const Duration(milliseconds: 16));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

/// Drive both the widget clock and the real storage isolate. Preserve the
/// original error and stack when an action fails on the worker clock.
Future<void> runWorkerAction(
  WidgetTester tester,
  Future<void> Function() action, {
  bool settle = true,
  bool widgetClock = false,
}) async {
  var done = false;
  Object? failure;
  StackTrace? trace;
  void start() {
    Future<void>.sync(action).then<void>(
      (_) {
        done = true;
      },
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        done = true;
      },
    );
  }

  if (widgetClock) {
    start();
  } else {
    await tester.runAsync(() async => start());
  }
  await pumpUntilWorker(tester, () => done, settle: settle);
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}
