import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Only existing internal surfaces can be Settings return destinations.
String safeSettingsReturnTarget(String? target) =>
    target == '/' ||
        target == '/workspace' ||
        target != null &&
            RegExp(r'^/(read|notebook|split)/[a-f0-9]{64}$').hasMatch(target)
    ? target!
    : '/';

final rootNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'BusyBooks root navigator',
);

/// Supplied by the application entry point so navigation clients do not
/// depend on the screens that implement the routes.
final appRouterProvider = Provider<GoRouter>(
  (ref) => throw StateError('The application router has not been provided.'),
);

final appLocationProvider = StreamProvider<Uri>((ref) async* {
  final source = ref.watch(appRouterProvider).routeInformationProvider,
      changes = StreamController<Uri>();
  void update() => changes.add(source.value.uri);
  source.addListener(update);
  ref.onDispose(() {
    source.removeListener(update);
    unawaited(changes.close());
  });
  yield source.value.uri;
  yield* changes.stream;
});
